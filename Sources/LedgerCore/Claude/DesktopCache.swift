import Foundation
import libzstd

/// Reads what the Claude desktop app caches on this Mac: recently opened chats, cloud sessions, /usage replies and the limit history.
/// Needs no sign-in and never touches cookies or the keychain. The catch: it only has what was opened in the desktop app.
public enum DesktopCache {
    static var root: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude") }
    public static var available: Bool { FileManager.default.fileExists(atPath: root.path) }

    public static func ingest(into store: Store) throws {
        guard available else { return }
        try? planHistory(store)
        try indexedDB(store)
        try httpUsage(store)
    }

    // MARK: Limit history

    private static func planHistory(_ store: Store) throws {
        let d = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("plan-usage-history.json"))) as? [String: Any]
        for s in (d?["samples"] as? [[String: Any]]) ?? [] {
            guard let t = (s["t"] as? NSNumber)?.intValue, let u = s["u"] as? [String: Any], let sd = (u["sd"] as? NSNumber)?.doubleValue else { continue }
            try store.run("INSERT OR IGNORE INTO quota(ts,five,week,origin) VALUES(?,?,?,'desktop')", [t, (u["fh"] as? NSNumber)?.doubleValue, sd])
        }
    }

    // MARK: IndexedDB

    private static func indexedDB(_ store: Store) throws {
        let dir = root.appendingPathComponent("IndexedDB/https_claude.ai_0.indexeddb.blob")
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        for case let f as URL in en {
            guard let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]), v.isRegularFile == true || v.fileSize ?? 0 > 0, let m = v.contentModificationDate else { continue }
            let key = "blob:" + f.path, stamp = "\(Int(m.timeIntervalSince1970)):\(v.fileSize ?? 0)"
            if try store.meta(key) == stamp { continue }
            // The desktop app may delete or rewrite these files at any time; skip one that cannot be read
            if let data = try? Data(contentsOf: f), let d = (try? V8Value.decode(data)) as? [String: Any] { try record(d, store) }
            try store.setMeta(key, stamp)
        }
    }

    private static func record(_ d: [String: Any], _ store: Store) throws {
        if let product = d["product"] as? String, let tree = d["tree"] as? [String: Any], let msgs = tree["messages"] as? [[String: Any]] {
            let id = d["conversationUuid"] as? String ?? "", updated = CloudIngest.int(d["conversationUpdatedAt"])
            if product == "code" { try CloudIngest.cloudEvents(session: id, events: msgs, fetched: updated, store: store) }
            else { try chat(id, tree, updated, store) }
            return
        }
        guard let cs = d["clientState"] as? [String: Any] else { return }
        for q in (cs["queries"] as? [[String: Any]]) ?? [] {
            guard let key = q["queryKey"] as? [Any], let name = key.first as? String, let st = q["state"] as? [String: Any], let data = st["data"] else { continue }
            func pages() -> [[String: Any]] {
                (((data as? [String: Any])?["pages"] as? [Any]) ?? []).flatMap { p -> [[String: Any]] in
                    if let a = p as? [[String: Any]] { return a }
                    let o = p as? [String: Any]; return (o?["data"] as? [[String: Any]]) ?? (o?["sessions"] as? [[String: Any]]) ?? []
                }
            }
            switch name {
            case "chat_conversation_list": try CloudIngest.chatList(pages(), store: store)
            case "sessions_api_list_sessions": try CloudIngest.cloudList(pages(), store: store)
            case "hub_transcript":
                if key.count > 2, let id = (key[2] as? [String: Any])?["uuid"] as? String, let t = data as? [String: Any] { try chat(id, t, CloudIngest.int(st["dataUpdatedAt"]), store) }
            default: break
            }
        }
    }

    private static func chat(_ id: String, _ tree: [String: Any], _ updated: Int, _ store: Store) throws {
        guard let msgs = tree["messages"] as? [[String: Any]] else { return }
        let model = (tree["facts"] as? [String: Any])?["model"] as? String ?? ""
        try CloudIngest.chat(id: id, title: "", model: model, hub: true, created: nil, updated: updated, messages: msgs, store: store)
    }

    // MARK: /usage in the HTTP cache

    private static func httpUsage(_ store: Store) throws {
        let dir = root.appendingPathComponent("Cache.noindex/Cache_Data")
        let since = Int(try store.meta("httpcache") ?? "0") ?? 0
        let now = Int(Date().timeIntervalSince1970)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let fresh = names.compactMap { n -> String? in
            var s = stat(); let p = dir.path + "/" + n
            guard stat(p, &s) == 0, s.st_mtimespec.tv_sec >= since - 60, s.st_size > 1000, s.st_size < 60_000 else { return nil }
            return p
        }
        let lock = NSLock(); var found: [(Int, [String: Any])] = []
        DispatchQueue.concurrentPerform(iterations: fresh.count) { i in
            guard let r = usageEntry(fresh[i]) else { return }
            lock.lock(); found.append(r); lock.unlock()
        }
        for (ts, d) in found { try CloudIngest.quota(d, at: ts, origin: "desktop", store: store) }
        try store.setMeta("httpcache", String(now))
    }

    /// Chromium simple cache: a 24-byte header (bytes 12-15 = key length), the key, the body, the response headers.
    private static func usageEntry(_ path: String) -> (Int, [String: Any])? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 700), head.count > 40 else { return nil }
        let klen = Int(head[12]) | Int(head[13]) << 8 | Int(head[14]) << 16
        guard klen > 60, klen < 640, 24 + klen <= head.count else { return nil }
        let key = String(decoding: head[24..<24 + klen], as: UTF8.self)
        guard key.contains("claude.ai/api/organizations/"), key.range(of: #"/usage(\?|$)"#, options: .regularExpression) != nil else { return nil }
        guard let all = FileManager.default.contents(atPath: path) else { return nil }
        let body = all.subdata(in: 24 + klen..<all.count)
        let tail = String(decoding: all, as: Unicode.ASCII.self)
        guard let dr = tail.range(of: #"(?i)\x00date:\s*[^\x00]+"#, options: .regularExpression) else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = f.date(from: tail[dr].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)) else { return nil }
        let json: Data
        if body.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) {
            var out = Data(count: 1 << 20)
            let n = out.withUnsafeMutableBytes { o in body.withUnsafeBytes { b -> Int in
                // The response headers follow the body directly, so ask where this frame really ends
                ZSTD_decompress(o.baseAddress!, 1 << 20, b.baseAddress!, frameSize(b)) } }
            guard ZSTD_isError(n) == 0 else { return nil }
            json = out.prefix(n)
        } else { json = body }
        guard let d = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        return (Int(date.timeIntervalSince1970 * 1000), d)
    }
    private static func frameSize(_ b: UnsafeRawBufferPointer) -> Int { let n = ZSTD_findFrameCompressedSize(b.baseAddress!, b.count); return ZSTD_isError(n) == 0 ? n : b.count }
}
