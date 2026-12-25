import Foundation
import SQLite3

/// Google list prices, US dollars per million tokens; output includes thinking. Source: ai.google.dev/gemini-api/docs/pricing, read on 2026-12-24.
/// From 2027-01-12 the Gemini 4 series charges extra for cache writes. The local records have no such field yet.
public enum GeminiPricing {
    public static let version = 1
    /// The prices of 3.8 Flash and 3.6 Flash double on 2027-01-01.
    static let flashChange = JSONLScanner.parseDate("2027-01-01T00:00:00Z")!
    static func price(_ m: String, _ ts: Int) -> (input: Double, cached: Double, output: Double)? {
        switch m {
        case "gemini-4-carbon": return (4, 0.20, 20)
        case "gemini-4-neon": return (3, 0.15, 15)
        case "gemini-4-hydrogen", "gemini-helium": return (1.50, 0.075, 7.50)
        case "gemini-3.8-flash", "gemini-3.6-flash": return ts < flashChange ? (0.75, 0.075, 3.75) : (1.50, 0.15, 7.50)
        default: return nil
        }
    }
    /// `input` excludes cache hits. Antigravity also offers Claude and GPT models, which use their own price tables.
    static func cost(model: String, ts: Int, input: Int, cached: Int, output: Int) -> Double? {
        if let p = price(model, ts) { return (Double(input) * p.input + Double(cached) * p.cached + Double(output) * p.output) / 1_000_000 }
        return Pricing.cost(model: model, usage: .init(input: input, output: output, cacheRead: cached))
            ?? CodexPricing.cost(model: model, input: input + cached, cached: cached, cacheWrite: 0, output: output, tier: nil)
    }
}

/// Reads the conversation databases Antigravity keeps on this Mac. Every generation has a gen_metadata row (protobuf) with real token counts.
/// Small helper requests, such as naming a conversation, are not recorded there and cannot be counted.
public enum AntigravityScanner {
    public static var root: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/conversations") }

    public static func scan(into store: Store, root: URL = root) throws {
        if try store.meta("ag_pricing") != String(GeminiPricing.version) { try store.exec("DELETE FROM meta WHERE k LIKE 'ag:%'"); try store.setMeta("ag_pricing", String(GeminiPricing.version)) }
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where n.hasSuffix(".db") {
            let f = root.appendingPathComponent(n)
            var stamp = ""
            for s in ["", "-wal"] { var st = stat(); if stat(f.path + s, &st) == 0 { stamp += "\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec);" } }
            if try store.meta("ag:" + n) == stamp { continue }
            // A database in WAL mode cannot be opened read-only. Copy it to a temporary folder and leave the original alone
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ag-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: tmp) }
            for s in ["", "-wal"] where FileManager.default.fileExists(atPath: f.path + s) { try? FileManager.default.copyItem(atPath: f.path + s, toPath: tmp.appendingPathComponent("c.db" + s).path) }
            guard let gens = read(tmp.appendingPathComponent("c.db").path) else { continue }
            try store.transaction {
                for g in gens {
                    try store.run("INSERT OR REPLACE INTO ag_usage VALUES(?,?,?,?,?,?,?)", [g.id, g.ts, g.model, g.input, g.cached, g.output,
                                  GeminiPricing.cost(model: g.model, ts: g.ts, input: g.input, cached: g.cached, output: g.output)])
                }
                try store.setMeta("ag:" + n, stamp)
            }
        }
    }

    struct Gen: Equatable { var id: String; var ts: Int; var model: String; var input: Int; var cached: Int; var output: Int }

    private static func read(_ path: String) -> [Gen]? {
        var db: OpaquePointer?; defer { sqlite3_close(db) }
        guard sqlite3_open(path, &db) == SQLITE_OK else { return nil }
        func rows(_ sql: String, _ f: (Int, [UInt8]) -> Void) -> Bool {
            var st: OpaquePointer?; defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return false }
            while sqlite3_step(st) == SQLITE_ROW { f(Int(sqlite3_column_int64(st, 0)), sqlite3_column_blob(st, 1).map { [UInt8](UnsafeRawBufferPointer(start: $0, count: Int(sqlite3_column_bytes(st, 1)))) } ?? []) }
            return true
        }
        var time: [Int: Int] = [:], out: [Gen] = []
        guard rows("SELECT idx,metadata FROM steps", { i, b in
            if let t = Proto(b)?.message(1), let s = t.int(1) { time[i] = s * 1000 + (t.int(2) ?? 0) / 1_000_000 }
        }), rows("SELECT idx,data FROM gen_metadata", { i, b in if let g = gen(b, time) { out.append(g) } }) else { return nil }
        return out
    }

    /// 1.4 is the usage: 2 uncached input, 3 output with thinking, 5 cache hits, 7 response id. 1.4.1 is a model number, not a token count.
    static func gen(_ b: [UInt8], _ time: [Int: Int]) -> Gen? {
        guard let g = Proto(b)?.message(1), let u = g.message(4), let id = u.string(7), !id.isEmpty else { return nil }
        // The time is on the step it produced, which follows the last input step
        let last = g.messages(20).first { $0.string(1) == "last_step_index" }?.string(2).flatMap(Int.init)
        guard let ts = last.flatMap({ time[$0 + 1] ?? time[$0] }) ?? time.values.min() else { return nil }
        return Gen(id: id, ts: ts, model: g.string(19) ?? "unknown", input: u.int(2) ?? 0, cached: u.int(5) ?? 0, output: u.int(3) ?? 0)
    }
}

/// Just enough protobuf to read values by field number, without a .proto file.
struct Proto {
    private var ints: [Int: Int] = [:], blobs: [Int: [[UInt8]]] = [:]
    init?(_ b: [UInt8]) {
        var p = 0
        func varint() -> UInt64? { var v: UInt64 = 0, s: UInt64 = 0; while p < b.count, s < 64 { let c = b[p]; p += 1; v |= UInt64(c & 127) << s; if c < 128 { return v }; s += 7 }; return nil }
        while p < b.count {
            guard let k = varint(), k >> 3 > 0, k >> 3 < 1 << 29 else { return nil }
            let f = Int(k >> 3)
            switch k & 7 {
            case 0: guard let v = varint() else { return nil }; ints[f] = Int(truncatingIfNeeded: v)
            case 1: p += 8
            case 5: p += 4
            case 2: guard let n = varint(), n <= UInt64(b.count - p) else { return nil }; blobs[f, default: []].append(Array(b[p..<p + Int(n)])); p += Int(n)
            default: return nil
            }
            if p > b.count { return nil }
        }
    }
    func int(_ f: Int) -> Int? { ints[f] }
    func string(_ f: Int) -> String? { blobs[f]?.first.flatMap { String(bytes: $0, encoding: .utf8) } }
    func message(_ f: Int) -> Proto? { blobs[f]?.first.flatMap(Proto.init) }
    func messages(_ f: Int) -> [Proto] { (blobs[f] ?? []).compactMap(Proto.init) }
}
