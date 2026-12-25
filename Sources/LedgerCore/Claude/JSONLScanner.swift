import Foundation

/// Scans the session logs Claude Code writes on this Mac (CLI, the Code tab of the desktop app, IDE extensions, subagents).
/// Only reads what was added to each file since the last scan.
public enum JSONLScanner {
    struct Hit { var id: String; var ts: Int; var model: String; var group: String; var usage: TokenUsage; var fast: Bool; var us: Bool }

    /// Extra folders: a `~/.claude/projects` copied or synced from another computer. Requests are deduplicated by message id, so overlaps are harmless.
    public static func extraRoots(_ store: Store) -> [String] { ((try? store.meta("extra_roots")) ?? "").split(separator: "\n").map(String.init) }
    public static func setExtraRoots(_ a: [String], _ store: Store) throws { try store.setMeta("extra_roots", a.joined(separator: "\n")) }

    static func roots(_ store: Store, home includeHome: Bool) -> [(URL, String)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let extra = extraRoots(store).map { (URL(fileURLWithPath: $0), "device") }
        guard includeHome else { return extra }
        return extra + [(home.appendingPathComponent(".claude/projects"), "code"),
                (home.appendingPathComponent(".config/claude/projects"), "code"),
                (home.appendingPathComponent("Library/Application Support/Claude/local-agent-mode-sessions"), "cowork")]
    }

    public static func scan(into store: Store, home: Bool = true, progress: ((Double) -> Void)? = nil) throws {
        var known: [String: (inode: Int, offset: Int)] = [:]
        try store.run("SELECT path,inode,offset FROM files") { known[$0.string(0)] = ($0.int(1), $0.int(2)) }

        struct Job { let path: String; let source: String; let inode: Int; let from: Int; let size: Int }
        var jobs: [Job] = []
        for (root, source) in roots(store, home: home) {
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let f as URL in en where f.pathExtension == "jsonl" {
                var s = stat()
                guard stat(f.path, &s) == 0, s.st_size > 0 else { continue }
                let size = Int(s.st_size), inode = Int(s.st_ino)
                var from = 0
                if let k = known[f.path], k.inode == inode, k.offset <= size { from = k.offset }
                if from < size { jobs.append(Job(path: f.path, source: source, inode: inode, from: from, size: size)) }
            }
        }
        jobs.sort { $0.size - $0.from > $1.size - $1.from }
        let total = Double(max(1, jobs.reduce(0) { $0 + $1.size - $1.from }))
        var done = 0.0
        var firstError: Error?
        let lock = NSLock()
        let gate = DispatchSemaphore(value: max(2, ProcessInfo.processInfo.activeProcessorCount - 4))
        let group = DispatchGroup()
        for j in jobs {
            gate.wait(); group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { gate.signal(); group.leave() }
                let (hits, end) = autoreleasepool { parse(path: j.path, from: j.from) }
                lock.lock(); defer { lock.unlock() }
                do {
                    try store.transaction {
                        for h in hits { try store.upsertUsage(id: h.id, ts: h.ts, source: j.source, model: h.model, group: h.group, usage: h.usage, fast: h.fast, usOnly: h.us) }
                        try store.run("INSERT OR REPLACE INTO files VALUES(?,?,?)", [j.path, j.inode, end])
                    }
                } catch { firstError = firstError ?? error }
                done += Double(j.size - j.from); progress?(done / total)
            }
        }
        group.wait()
        if let e = firstError { throw e }
    }

    private static let needle = Array(#""usage":{"#.utf8)
    private static let kind = Array(#""type":"assistant""#.utf8)

    /// Returns the requests found and the position reached. An unfinished last line is left for the next scan.
    static func parse(path: String, from: Int) -> ([Hit], Int) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped), data.count > from else { return ([], from) }
        // One message spans several lines; merge them per file first to save database writes
        var best: [String: Hit] = [:]
        var end = from
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.baseAddress!
            var p = from
            while p < raw.count, let nl = memchr(base + p, 10, raw.count - p) {
                let len = UnsafeRawPointer(nl) - (base + p)
                if len > 200, memmem(base + p, len, needle, needle.count) != nil, memmem(base + p, len, kind, kind.count) != nil {
                    autoreleasepool {
                        let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + p), count: len, deallocator: .none)
                        if let h = hit(line) {
                            if let old = best[h.id] {
                                if h.usage.output > old.usage.output { var n = h; n.ts = min(h.ts, old.ts); best[h.id] = n }
                                else if h.ts < old.ts { best[h.id]!.ts = h.ts }
                            } else { best[h.id] = h }
                        }
                    }
                }
                p += len + 1
                end = p
            }
        }
        return (Array(best.values), end)
    }

    private static func hit(_ line: Data) -> Hit? {
        guard let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any], d["type"] as? String == "assistant",
              let m = d["message"] as? [String: Any], let u = m["usage"] as? [String: Any],
              let model = m["model"] as? String, model != "<synthetic>",
              let ts = parseDate(d["timestamp"] as? String) else { return nil }
        let id = (m["id"] as? String) ?? (d["requestId"] as? String) ?? (d["uuid"] as? String) ?? ""
        guard !id.isEmpty else { return nil }
        return Hit(id: id, ts: ts, model: Pricing.normalize(model), group: (d["cwd"] as? String) ?? "", usage: parseUsage(u),
                   fast: u["speed"] as? String == "fast", us: u["inference_geo"] as? String == "us")
    }

    static func parseUsage(_ u: [String: Any]) -> TokenUsage {
        func i(_ d: [String: Any]?, _ k: String) -> Int { (d?[k] as? NSNumber)?.intValue ?? 0 }
        let cc = u["cache_creation"] as? [String: Any]
        let total = i(u, "cache_creation_input_tokens"), h1 = i(cc, "ephemeral_1h_input_tokens")
        return TokenUsage(input: i(u, "input_tokens"), output: i(u, "output_tokens"), cacheRead: i(u, "cache_read_input_tokens"),
                          cacheWrite5m: max(0, total - h1), cacheWrite1h: h1,
                          webSearches: i(u["server_tool_use"] as? [String: Any], "web_search_requests"))
    }

    /// Milliseconds since 1970. The logs only use the "2026-12-24T11:31:24.123Z" form, and this is far faster than ISO8601DateFormatter.
    public static func parseDate(_ s: String?) -> Int? {
        guard let s, s.utf8.count >= 19 else { return nil }
        let b = Array(s.utf8)
        func n(_ a: Int, _ c: Int) -> Int? { var v = 0; for i in a..<a + c { let d = Int(b[i]) - 48; guard (0...9).contains(d) else { return nil }; v = v * 10 + d }; return v }
        guard let y = n(0, 4), let mo = n(5, 2), let d = n(8, 2), let h = n(11, 2), let mi = n(14, 2), let se = n(17, 2) else { return nil }
        var ms = 0, i = 19
        if i < b.count, b[i] == 46 { i += 1; var scale = 100; while i < b.count, b[i] >= 48, b[i] <= 57 { ms += (Int(b[i]) - 48) * scale; scale /= 10; i += 1 } }
        var off = 0
        if i + 5 < b.count, b[i] == 43 || b[i] == 45, let oh = n(i + 1, 2), let om = n(i + 4, 2) { off = (oh * 60 + om) * (b[i] == 43 ? 60 : -60) }
        // Howard Hinnant days_from_civil
        let yy = mo <= 2 ? y - 1 : y, era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return ((era * 146097 + doe - 719468) * 86400 + h * 3600 + mi * 60 + se - off) * 1000 + ms
    }
}
