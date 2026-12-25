import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct LedgerError: LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// A thin wrapper around SQLite. Every access goes through one lock.
public final class Store: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenLedger/ledger.sqlite")
    }

    public init(url: URL = Store.defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw LedgerError("Cannot open the database at \(url.path)") }
        sqlite3_busy_timeout(db, 5000)
        try exec("""
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, inode INTEGER, offset INTEGER);
        -- One row per model request with real usage in a local log. source: code | cowork | device
        CREATE TABLE IF NOT EXISTS usage(
          id TEXT PRIMARY KEY, ts INTEGER, source TEXT, model TEXT, grp TEXT,
          inp INTEGER, out INTEGER, cr INTEGER, cw5 INTEGER, cw1 INTEGER, ws INTEGER,
          fast INTEGER, us INTEGER, cost REAL) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS usage_ts ON usage(ts);
        CREATE TABLE IF NOT EXISTS cloud(
          id TEXT PRIMARY KEY, title TEXT, kind TEXT, created INTEGER, updated INTEGER, fetched INTEGER) WITHOUT ROWID;
        -- Running totals from the result events of cloud sessions; since = the increment the service reports since the last result.
        CREATE TABLE IF NOT EXISTS cloud_results(
          session TEXT, ts INTEGER, model TEXT, cum REAL, since REAL, inp INTEGER, out INTEGER, cr INTEGER, cw INTEGER,
          PRIMARY KEY(session, ts, model)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS chats(
          id TEXT PRIMARY KEY, title TEXT, model TEXT, created INTEGER, updated INTEGER, fetched INTEGER, session TEXT) WITHOUT ROWID;
        -- Running total in the session metadata, one row per change. It stands still while a round runs; anchor = the moment it was true.
        CREATE TABLE IF NOT EXISTS session_usage(
          session TEXT, ts INTEGER, cost REAL, tokens INTEGER, anchor INTEGER, PRIMARY KEY(session, ts)) WITHOUT ROWID;
        -- Every model call of a background session, subagents included. txt = tokens counted from the text, because most events
        -- come without the final output count.
        CREATE TABLE IF NOT EXISTS session_calls(
          id TEXT PRIMARY KEY, session TEXT, ts INTEGER, model TEXT, inp INTEGER, out INTEGER, txt REAL, cr INTEGER, cw5 INTEGER, cw1 INTEGER, ws INTEGER) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS session_calls_session ON session_calls(session, ts);
        -- How far a session has been read: when, whether it was running, the unbroken stretch of events, and the last start or end of a round.
        CREATE TABLE IF NOT EXISTS session_state(
          session TEXT PRIMARY KEY, read INTEGER, running INTEGER, seen_from INTEGER, seen_to INTEGER, mark INTEGER) WITHOUT ROWID;
        -- One row per assistant reply in a chat. Estimated, not measured.
        CREATE TABLE IF NOT EXISTS chat_turns(
          id TEXT PRIMARY KEY, chat TEXT, ts INTEGER, model TEXT, calls INTEGER,
          inp INTEGER, out INTEGER, cr INTEGER, cw INTEGER, ws INTEGER, cost REAL) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS chat_turns_ts ON chat_turns(ts);
        -- Snapshots of /usage. share_* = points of the weekly limit per product (seven_day_breakdown), fable = points used by Fable.
        CREATE TABLE IF NOT EXISTS quota(
          ts INTEGER PRIMARY KEY, five REAL, five_reset INTEGER, week REAL, week_reset INTEGER, week_start INTEGER,
          share_code REAL, share_chat REAL, share_cowork REAL, share_other REAL, origin TEXT, fable REAL);
        -- Codex. inp includes cached and cw; copied = duplicated by a fork, so its time cannot be trusted
        CREATE TABLE IF NOT EXISTS cx_files(path TEXT PRIMARY KEY, inode INTEGER, offset INTEGER, created INTEGER, forked INTEGER, model TEXT, tier TEXT);
        CREATE TABLE IF NOT EXISTS cx_usage(
          id TEXT PRIMARY KEY, ts INTEGER, copied INTEGER, model TEXT, tier TEXT,
          inp INTEGER, cached INTEGER, cw INTEGER, out INTEGER, cost REAL, base REAL) WITHOUT ROWID;   -- base: without the long-context surcharge
        CREATE INDEX IF NOT EXISTS cx_usage_ts ON cx_usage(ts);
        CREATE TABLE IF NOT EXISTS cx_days(day INTEGER PRIMARY KEY, tokens INTEGER);   -- whole account, UTC days
        -- Account-wide detail from the ChatGPT usage page: percent of the limit per model and UTC day, all devices, credits included
        DROP TABLE IF EXISTS cx_credits;
        CREATE TABLE IF NOT EXISTS cx_share(day INTEGER, model TEXT, pct REAL, PRIMARY KEY(day, model)) WITHOUT ROWID;
        -- Antigravity. inp excludes cached, out includes thinking
        CREATE TABLE IF NOT EXISTS ag_usage(id TEXT PRIMARY KEY, ts INTEGER, model TEXT, inp INTEGER, cached INTEGER, out INTEGER, cost REAL) WITHOUT ROWID;
        -- Latest Antigravity account limits, used = 0...1
        CREATE TABLE IF NOT EXISTS ag_limits(bucket TEXT PRIMARY KEY, ts INTEGER, used REAL, reset INTEGER) WITHOUT ROWID;
        DROP TABLE IF EXISTS ag_quota; DROP TABLE IF EXISTS ag_plan; DROP TABLE IF EXISTS ag_reported;
        CREATE TABLE IF NOT EXISTS cx_quota(ts INTEGER PRIMARY KEY, week REAL, week_reset INTEGER, five REAL, five_reset INTEGER, credits REAL);
        """)
        let schema = Int(try meta("schema") ?? "1") ?? 1
        if schema < 2 {
            // Early databases lack the fable column. Snapshots can be read back from the cache, so add it and rescan
            try? exec("ALTER TABLE quota ADD COLUMN fable REAL"); try run("DELETE FROM meta WHERE k='httpcache'")
        }
        // 3: the background session of each chat; the estimator constants changed too, so transcripts are read again
        if schema < 3 { try? exec("ALTER TABLE chats ADD COLUMN session TEXT"); try exec("UPDATE chats SET fetched=0; DELETE FROM meta WHERE k LIKE 'blob:%'"); try setMeta("schema", "3") }
        // 4: the moment a running total was true
        if schema < 4 { try? exec("ALTER TABLE session_usage ADD COLUMN anchor INTEGER"); try setMeta("schema", "4") }
        if try meta("pricing") != String(Pricing.version) { try reprice(); try setMeta("pricing", String(Pricing.version)) }
    }
    deinit { sqlite3_close(db) }

    public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let m = err.map { String(cString: $0) } ?? "?"; sqlite3_free(err); throw LedgerError("SQLite: \(m)")
        }
    }

    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    @discardableResult
    public func run(_ sql: String, _ args: [Any?] = [], row: ((Row) -> Void)? = nil) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw LedgerError("SQLite: \(String(cString: sqlite3_errmsg(db)))") }
        defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as Double: sqlite3_bind_double(st, n, v)
            case let v as Bool: sqlite3_bind_int(st, n, v ? 1 : 0)
            case let v as String: sqlite3_bind_text(st, n, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(st, n)
            }
        }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW { row?(Row(st: st!)) }
            else if rc == SQLITE_DONE { break }
            else { throw LedgerError("SQLite: \(String(cString: sqlite3_errmsg(db)))") }
        }
        return Int(sqlite3_changes(db))
    }

    public struct Row {
        let st: OpaquePointer
        public func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(st, i)) }
        public func double(_ i: Int32) -> Double { sqlite3_column_double(st, i) }
        public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(st, i) == SQLITE_NULL }
        public func optDouble(_ i: Int32) -> Double? { isNull(i) ? nil : double(i) }
        public func string(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    }

    public func meta(_ k: String) throws -> String? {
        var v: String?
        try run("SELECT v FROM meta WHERE k=?", [k]) { v = $0.string(0) }
        return v
    }
    public func setMeta(_ k: String, _ v: String) throws { try run("INSERT OR REPLACE INTO meta VALUES(?,?)", [k, v]) }

    /// The same request shows up many times in the logs: one line per content block, and resume or fork copies whole stretches.
    /// Deduplicate by message id. Lines written while streaming have a smaller output, so keep the one with the largest.
    public func upsertUsage(id: String, ts: Int, source: String, model: String, group: String, usage u: TokenUsage, fast: Bool, usOnly: Bool, cost: Double? = nil) throws {
        let c = cost ?? Pricing.cost(model: model, usage: u, fast: fast, usOnly: usOnly)
        try run("""
        INSERT INTO usage VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET ts=min(ts,excluded.ts), inp=excluded.inp, out=excluded.out, cr=excluded.cr,
          cw5=excluded.cw5, cw1=excluded.cw1, ws=excluded.ws, fast=excluded.fast, us=excluded.us, cost=excluded.cost
        WHERE excluded.out>out OR (excluded.out=out AND excluded.ts<ts)
        """, [id, ts, source, model, group, u.input, u.output, u.cacheRead, u.cacheWrite5m, u.cacheWrite1h, u.webSearches, fast, usOnly, c])
    }

    private func reprice() throws {
        var rows: [(String, Double?)] = []
        try run("SELECT id,model,inp,out,cr,cw5,cw1,ws,fast,us FROM usage") { r in
            let u = TokenUsage(input: r.int(2), output: r.int(3), cacheRead: r.int(4), cacheWrite5m: r.int(5), cacheWrite1h: r.int(6), webSearches: r.int(7))
            rows.append((r.string(0), Pricing.cost(model: r.string(1), usage: u, fast: r.int(8) == 1, usOnly: r.int(9) == 1)))
        }
        try transaction { for (id, c) in rows { try run("UPDATE usage SET cost=? WHERE id=?", [c, id]) } }
    }
}
