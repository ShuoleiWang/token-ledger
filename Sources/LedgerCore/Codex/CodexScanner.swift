import Foundation
import libzstd

/// Scans the session logs Codex writes on this Mac (CLI, ChatGPT desktop app, IDE extensions all use ~/.codex). Codex compresses old logs to .zst.
///
/// A forked session rewrites its parent's whole history and stamps it with the time of the fork, so files cannot simply be added up.
/// "Session total + this request" identifies a request and counts it once across all logs. If there are several copies, the one that
/// was not written at the moment of the fork wins, because its time is real. Requests that only exist in a fork still count, at the time of the fork.
public enum CodexScanner {
    static var roots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent(".codex/sessions"), home.appendingPathComponent(".codex/archived_sessions")]
    }

    public static func scan(into store: Store, home: Bool = true, progress: ((Double) -> Void)? = nil) throws {
        try repriceIfNeeded(store)
        var known: [String: (inode: Int, offset: Int, state: State)] = [:]
        try store.run("SELECT path,inode,offset,created,forked,model,tier FROM cx_files") {
            known[$0.string(0)] = ($0.int(1), $0.int(2), State(created: $0.int(3), forked: $0.int(4) == 1, model: $0.isNull(5) ? nil : $0.string(5), tier: $0.isNull(6) ? nil : $0.string(6)))
        }
        struct Job { let path: String; let inode: Int; let from: Int; let size: Int; let state: State }
        var jobs: [Job] = []
        for root in (home ? roots : []) + JSONLScanner.extraRoots(store).map({ URL(fileURLWithPath: $0) }) {
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let f as URL in en where f.lastPathComponent.hasPrefix("rollout-") && (f.pathExtension == "jsonl" || f.path.hasSuffix(".jsonl.zst")) {
                var s = stat()
                guard stat(f.path, &s) == 0, s.st_size > 0 else { continue }
                let size = Int(s.st_size), inode = Int(s.st_ino)
                if let k = known[f.path], k.inode == inode, k.offset <= size {
                    if k.offset < size { jobs.append(Job(path: f.path, inode: inode, from: f.pathExtension == "zst" ? 0 : k.offset, size: size, state: f.pathExtension == "zst" ? State() : k.state)) }
                } else { jobs.append(Job(path: f.path, inode: inode, from: 0, size: size, state: State())) }
            }
        }
        jobs.sort { $0.size - $0.from > $1.size - $1.from }
        let total = Double(max(1, jobs.reduce(0) { $0 + $1.size - $1.from }))
        var done = 0.0, firstError: Error?
        let lock = NSLock(), gate = DispatchSemaphore(value: max(2, ProcessInfo.processInfo.activeProcessorCount - 4)), group = DispatchGroup()
        for j in jobs {
            gate.wait(); group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { gate.signal(); group.leave() }
                let p = Parser(j.state)
                let end = autoreleasepool { j.path.hasSuffix(".zst") ? (readZstd(j.path, p) ? j.size : nil) : readPlain(j.path, j.from, p) }
                lock.lock(); defer { lock.unlock() }
                do {
                    // If a compressed file fails halfway, record nothing and try again next time
                    if let end { try store.transaction { try save(p, store); try store.run("INSERT OR REPLACE INTO cx_files VALUES(?,?,?,?,?,?,?)", [j.path, j.inode, end, p.state.created, p.state.forked, p.state.model, p.state.tier]) } }
                } catch { firstError = firstError ?? error }
                done += Double(j.size - j.from); progress?(done / total)
            }
        }
        group.wait()
        if let e = firstError { throw e }
    }

    private static func save(_ p: Parser, _ store: Store) throws {
        for r in p.rows {
            // Some old logs have usage before the first turn_context; use the first model named in the same file
            let model = r.model ?? p.firstModel ?? "unknown"
            try store.run("""
            INSERT INTO cx_usage VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET ts=excluded.ts, copied=excluded.copied, model=excluded.model, tier=excluded.tier, cost=excluded.cost, base=excluded.base
            WHERE excluded.copied<copied OR (excluded.copied=copied AND excluded.ts<ts)
            """, [r.id, r.ts, r.copied, model, r.tier, r.u[0], r.u[1], r.u[2], r.u[3],
                  price(model, r.u, r.tier, true), price(model, r.u, r.tier, false)])
        }
        for q in p.quota { try CodexAccount.save(q, store) }
    }

    private static func price(_ m: String, _ u: [Int], _ tier: String?, _ long: Bool) -> Double? { CodexPricing.cost(model: m, input: u[0], cached: u[1], cacheWrite: u[2], output: u[3], tier: tier, longRates: long) }

    static func repriceIfNeeded(_ store: Store) throws {
        guard try store.meta("cx_pricing") != String(CodexPricing.version) else { return }
        try reprice(store); try store.setMeta("cx_pricing", String(CodexPricing.version))
    }
    static func reprice(_ store: Store, _ filter: String = "", _ args: [Any?] = [], as model: String? = nil) throws {
        var rows: [(String, String, Double?, Double?)] = []
        try store.run("SELECT id,model,inp,cached,cw,out,tier FROM cx_usage \(filter)", args) {
            let u = [$0.int(2), $0.int(3), $0.int(4), $0.int(5)], t = $0.isNull(6) ? nil : $0.string(6), m = model ?? $0.string(1)
            rows.append(($0.string(0), m, price(m, u, t, true), price(m, u, t, false)))
        }
        try store.transaction { for (id, m, c, b) in rows { try store.run("UPDATE cx_usage SET model=?, cost=?, base=? WHERE id=?", [m, c, b, id]) } }
    }

    struct State { var created = 0; var forked = false; var model: String?; var tier: String? }

    final class Parser {
        struct Row { var id: String; var ts: Int; var copied: Bool; var model: String?; var tier: String?; var u: [Int] }
        var state: State
        var firstModel: String?
        var rows: [Row] = []
        var quota: [CodexAccount.Quota] = []
        private var seen = Set<String>()
        init(_ s: State) { state = s; firstModel = s.model }

        private static let marks = ["\"token_count\"", "\"turn_context\"", "\"session_meta\"", "thread_settings_applied"].map { Array($0.utf8) }
        /// Only these lines matter. The type is near the start, so there is no need to look at all of a line that can be several MB
        static func wanted(_ p: UnsafeRawPointer, _ n: Int) -> Bool { marks.contains { memmem(p, min(n, 400), $0, $0.count) != nil } }

        func line(_ p: UnsafeRawPointer, _ n: Int) {
            autoreleasepool {
                guard let d = try? JSONSerialization.jsonObject(with: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: p), count: n, deallocator: .none)) as? [String: Any],
                      let x = d["payload"] as? [String: Any], let ts = JSONLScanner.parseDate(d["timestamp"] as? String) else { return }
                switch (d["type"] as? String, x["type"] as? String) {
                case ("session_meta", _):
                    if state.created == 0 { state.created = JSONLScanner.parseDate(x["timestamp"] as? String) ?? ts; state.forked = x["forked_from_id"] is String }
                case ("turn_context", _): use(x["model"] as? String)
                case (_, "thread_settings_applied"):
                    guard let s = x["thread_settings"] as? [String: Any] else { return }
                    use(s["model"] as? String); state.tier = s["service_tier"] as? String
                case (_, "token_count"):
                    if let q = CodexAccount.Quota(limits: x["rate_limits"] as? [String: Any], ts: ts), !copied(ts), quota.last.map({ !$0.same(q) }) ?? true { quota.append(q) }
                    guard let i = x["info"] as? [String: Any], let a = Self.four(i["total_token_usage"]), let b = Self.four(i["last_token_usage"]), b.contains(where: { $0 > 0 }) else { return }
                    let id = (a + b).map(String.init).joined(separator: ",")
                    if seen.insert(id).inserted { rows.append(Row(id: id, ts: ts, copied: copied(ts), model: state.model, tier: state.tier, u: b)) }
                default: break
                }
            }
        }
        private func use(_ m: String?) { if let m { state.model = m; if firstModel == nil { firstModel = m } } }
        /// A fork writes its copied history in an instant after it is created; no real request is that fast
        private func copied(_ ts: Int) -> Bool { state.forked && ts - state.created < 2000 }
        static func four(_ v: Any?) -> [Int]? {
            guard let u = v as? [String: Any] else { return nil }
            return ["input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens"].map { (u[$0] as? NSNumber)?.intValue ?? 0 }
        }
    }

    /// Returns the position reached. An unfinished last line is left for the next scan.
    private static func readPlain(_ path: String, _ from: Int, _ p: Parser) -> Int? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped), data.count > from else { return nil }
        return data.withUnsafeBytes { raw in
            let base = raw.baseAddress!; var at = from
            while at < raw.count, let nl = memchr(base + at, 10, raw.count - at) {
                let n = UnsafeRawPointer(nl) - (base + at)
                if Parser.wanted(base + at, n) { p.line(base + at, n) }
                at += n + 1
            }
            return at
        }
    }

    private static func readZstd(_ path: String, _ p: Parser) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped), let z = ZSTD_createDStream() else { return false }
        defer { ZSTD_freeDStream(z) }
        let cap = 1 << 20, buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16); defer { buf.deallocate() }
        var line: [UInt8] = [], skip = false       // a line that spans chunks; drop long lines that are known to be useless instead of buffering them
        func flush() { if !skip, !line.isEmpty { line.withUnsafeBytes { if Parser.wanted($0.baseAddress!, $0.count) { p.line($0.baseAddress!, $0.count) } } }; line.removeAll(keepingCapacity: true); skip = false }
        return data.withUnsafeBytes { raw in
            var i = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0), left = 1
            while i.pos < i.size || left > 0 {
                var o = ZSTD_outBuffer(dst: buf, size: cap, pos: 0); let before = i.pos
                left = ZSTD_decompressStream(z, &o, &i)
                if ZSTD_isError(left) != 0 { return false }
                var at = 0
                while at < o.pos {
                    let nl = memchr(buf + at, 10, o.pos - at), n = nl.map { UnsafeRawPointer($0) - UnsafeRawPointer(buf + at) } ?? o.pos - at
                    if nl != nil, line.isEmpty, !skip { if Parser.wanted(buf + at, n) { p.line(buf + at, n) } }
                    else {
                        if !skip { line.append(contentsOf: UnsafeRawBufferPointer(start: buf + at, count: n)); if line.count > 400, !line.withUnsafeBytes({ Parser.wanted($0.baseAddress!, $0.count) }) { skip = true; line.removeAll(keepingCapacity: true) } }
                        if nl != nil { flush() }
                    }
                    at += n + 1
                }
                if o.pos == 0, i.pos == before { return left == 0 }      // no progress: a clean end or an incomplete file
            }
            flush()
            return true
        }
    }
}
