import Foundation

/// Account-wide data: total tokens per day on all devices, and the limits. Read through the app-server that ships with Codex.
/// It handles its own credentials; this code never sees them and only calls two read methods.
public enum CodexAccount {
    public struct Quota: Sendable {
        var ts: Int; var week: Double?; var weekReset: Int?; var five: Double?; var fiveReset: Int?; var credits: Double?
        /// snake_case in the logs, camelCase from the app-server, same content.
        init?(limits d: [String: Any]?, ts: Int) {
            guard let d, ((d["limit_id"] ?? d["limitId"]) as? String ?? "codex") == "codex" else { return nil }
            self.ts = ts
            for k in ["primary", "secondary"] {
                guard let w = d[k] as? [String: Any], let p = CloudIngest.dbl(w["used_percent"] ?? w["usedPercent"]) else { continue }
                let reset = CloudIngest.dbl(w["resets_at"] ?? w["resetsAt"]).map { Int($0) * 1000 }
                if CloudIngest.int(w["window_minutes"] ?? w["windowDurationMins"]) >= 1440 { week = p; weekReset = reset } else { five = p; fiveReset = reset }
            }
            if let c = d["credits"] as? [String: Any], (c["has_credits"] ?? c["hasCredits"]) as? Bool == true { credits = (c["balance"] as? String).flatMap(Double.init) }
            if week == nil, five == nil { return nil }
        }
        func same(_ o: Quota) -> Bool { week == o.week && weekReset == o.weekReset && five == o.five && credits == o.credits }
    }
    /// Daily detail from the ChatGPT usage page: percent of the limit per model. The field is called credits, but `units` says what it is.
    /// Anything other than percent is refused with false.
    @discardableResult
    public static func share(_ d: [String: Any], _ store: Store) throws -> Bool {
        guard d["units"] as? String == "percent", let days = d["data"] as? [[String: Any]] else { return false }
        try store.transaction {
            for x in days {
                guard let s = x["date"] as? String, let ts = JSONLScanner.parseDate(String(s.prefix(10)) + "T00:00:00Z") else { continue }
                var rows: [String: Double] = [:]
                for m in (x["models"] as? [[String: Any]]) ?? [] { rows[m["model"] as? String ?? "", default: 0] += CloudIngest.dbl(m["credits"]) ?? 0 }
                rows = rows.filter { $0.value > 0 }
                if rows.isEmpty { continue }        // The service keeps about 90 days and then returns empty ones; those must not overwrite what is stored
                try store.run("DELETE FROM cx_share WHERE day=?", [ts / 86_400_000])
                for (m, p) in rows { try store.run("INSERT INTO cx_share VALUES(?,?,?)", [ts / 86_400_000, m, p]) }
            }
        }
        try relabel(store)
        return true
    }

    /// The logs name the model that was requested, but the server may already run a newer one: in November 2026 it billed gpt-6-astra as gpt-6.2-astra, at less than half the price.
    /// If the account has no usage of a model that day but does have its sibling from the same line, relabel and reprice. The last two days may still be incomplete, so leave them.
    static func relabel(_ store: Store, now: Int = Int(Date().timeIntervalSince1970 * 1000)) throws {
        var share: [Int: [String: Double]] = [:], jobs: [(Int, String, String)] = []
        try store.run("SELECT day,model,pct FROM cx_share WHERE day<?", [now / 86_400_000 - 1]) { share[$0.int(0), default: [:]][$0.string(1)] = $0.double(2) }
        func line(_ m: String) -> Substring { m.split(separator: "-").last ?? "" }
        try store.run("SELECT DISTINCT ts/86400000,model FROM cx_usage WHERE model LIKE 'gpt-%'") {
            let m = $0.string(1); guard let s = share[$0.int(0)], (s[m] ?? 0) < 0.005 else { return }
            if let to = s.filter({ $0.key != m && line($0.key) == line(m) && $0.value > 0.05 }).max(by: { $0.value < $1.value })?.key { jobs.append(($0.int(0), m, to)) }
        }
        for (d, from, to) in jobs { try CodexScanner.reprice(store, "WHERE ts/86400000=\(d) AND model=?", [from], as: to) }
    }
    static func save(_ q: Quota, _ store: Store) throws { try store.run("INSERT OR REPLACE INTO cx_quota VALUES(?,?,?,?,?,?)", [q.ts, q.week, q.weekReset, q.five, q.fiveReset, q.credits]) }

    static var binary: URL? {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        var c = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"].map { URL(fileURLWithPath: $0) }
        let ext = home.appendingPathComponent(".vscode/extensions")
        for n in ((try? fm.contentsOfDirectory(atPath: ext.path)) ?? []).filter({ $0.hasPrefix("openai.chatgpt-") }).sorted().reversed() { c.append(ext.appendingPathComponent(n + "/bin/macos-aarch64/codex")) }
        return c.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static func refresh(_ store: Store) throws {
        guard let bin = binary else { return }
        let rpc = try RPC(bin); defer { rpc.stop() }
        _ = try rpc.call("initialize", ["clientInfo": ["name": "token-ledger", "title": "token-ledger", "version": "0.2.0"]])
        try rpc.notify("initialized")
        let limits = try rpc.call("account/rateLimits/read"), usage = try rpc.call("account/usage/read")
        if let q = Quota(limits: limits["rateLimits"] as? [String: Any], ts: Int(Date().timeIntervalSince1970 * 1000)) { try save(q, store) }
        try days(usage, store)
    }

    static func days(_ usage: [String: Any], _ store: Store) throws {
        for b in (usage["dailyUsageBuckets"] as? [[String: Any]]) ?? [] {
            // Days are UTC
            guard let d = b["startDate"] as? String, let ts = JSONLScanner.parseDate(d + "T00:00:00Z"), let n = b["tokens"] as? NSNumber else { continue }
            try store.run("INSERT OR REPLACE INTO cx_days VALUES(?,?)", [ts / 86_400_000, n.intValue])
        }
    }

    /// JSON-RPC, one message per line. The process exits after every use and never stays around.
    private final class RPC: @unchecked Sendable {
        private let p = Process(), input = Pipe(), output = Pipe(), lock = NSLock(), signal = DispatchSemaphore(value: 0)
        private var buffer = Data(), replies: [Int: [String: Any]] = [:], next = 1, closed = false
        init(_ bin: URL) throws {
            p.executableURL = bin; p.arguments = ["app-server"]; p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
            output.fileHandleForReading.readabilityHandler = { [weak self] h in self?.receive(h.availableData) }
            try p.run()
        }
        private func receive(_ d: Data) {
            lock.lock(); defer { lock.unlock(); signal.signal() }
            if d.isEmpty { closed = true; output.fileHandleForReading.readabilityHandler = nil; return }
            buffer.append(d)
            while let nl = buffer.firstIndex(of: 10) {
                if let o = try? JSONSerialization.jsonObject(with: buffer[buffer.startIndex..<nl]) as? [String: Any], let id = (o["id"] as? NSNumber)?.intValue, o["method"] == nil { replies[id] = o }
                buffer.removeSubrange(buffer.startIndex...nl)
            }
        }
        private func send(_ o: [String: Any]) throws { try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: o) + [10]) }
        func notify(_ m: String) throws { try send(["method": m]) }
        func call(_ m: String, _ params: [String: Any]? = nil) throws -> [String: Any] {
            let id = next; next += 1
            var o: [String: Any] = ["id": id, "method": m]; if let params { o["params"] = params }
            try send(o)
            let end = Date().addingTimeInterval(30)
            while Date() < end {
                lock.lock(); let r = replies.removeValue(forKey: id), dead = closed; lock.unlock()
                if let r { if let e = r["error"] as? [String: Any] { throw LedgerError("Codex \(m): \(e["message"] as? String ?? "error")") }; return r["result"] as? [String: Any] ?? [:] }
                if dead { throw LedgerError("the Codex app-server exited early") }
                _ = signal.wait(timeout: .now() + 1)
            }
            throw LedgerError("Codex \(m) did not answer within 30 seconds")
        }
        func stop() { output.fileHandleForReading.readabilityHandler = nil; try? input.fileHandleForWriting.close(); if p.isRunning { p.terminate() } }
    }
}
