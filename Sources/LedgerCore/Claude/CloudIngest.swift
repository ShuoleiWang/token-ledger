import Foundation

/// Stores claude.ai data, from the desktop cache or from the service after signing in. Both use the same fields and share this parsing.
public enum CloudIngest {
    static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
    static func dbl(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    // MARK: /usage

    @discardableResult
    public static func quota(_ d: [String: Any], at ts: Int, origin: String, store: Store) throws -> Bool {
        guard let w = d["seven_day"] as? [String: Any], let week = dbl(w["utilization_precise"]) ?? dbl(w["utilization"]) else { return false }
        let f = d["five_hour"] as? [String: Any]
        var share: [String: Double] = [:], start: Int?
        if let b = d["seven_day_breakdown"] as? [String: Any], let rows = b["rows"] as? [[String: Any]] {
            start = JSONLScanner.parseDate(b["window_started_at"] as? String)
            for r in rows {
                guard let k = r["key"] as? String else { continue }
                // percent is a share of what was used; times the precise total it is finer than the rounded percent_of_limit
                if let p = dbl(r["percent"]) { share[k] = week * p / 100 } else if let p = dbl(r["percent_of_limit"]) { share[k] = p }
            }
        }
        // Fable has a weekly limit of its own; convert it to points of the overall weekly limit
        var fable: Double?
        if let limits = d["limits"] as? [[String: Any]], let shares = d["weekly_scoped_shares"] as? [[String: Any]] {
            for x in shares {
                let i = int(x["limit_index"]); guard limits.indices.contains(i), let scope = limits[i]["scope"] as? [String: Any], let m = scope["model"] as? [String: Any],
                    (m["display_name"] as? String)?.lowercased().contains("fable") == true, let p = dbl(limits[i]["percent_precise"]) ?? dbl(limits[i]["percent"]), let a = dbl(x["allowance_percent_of_weekly"]) else { continue }
                fable = p * a / 100
            }
        }
        let known: Set = ["claude_code", "chat", "cowork"]
        let has = !share.isEmpty
        let other = share.filter { !known.contains($0.key) }.values.reduce(0, +)
        try store.run("INSERT OR REPLACE INTO quota VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", [
            ts, dbl(f?["utilization_precise"]) ?? dbl(f?["utilization"]), JSONLScanner.parseDate(f?["resets_at"] as? String), week,
            JSONLScanner.parseDate(w["resets_at"] as? String), start,
            has ? share["claude_code"] ?? 0 : nil, has ? share["chat"] ?? 0 : nil, has ? share["cowork"] ?? 0 : nil, has ? other : nil, origin, fable])
        return true
    }

    // MARK: chat

    public static func chat(id: String, title: String, model: String, hub: Bool, created: Int?, updated: Int, messages: [[String: Any]], store: Store) throws {
        let turns = ChatEstimator.turns(messages: messages, model: model, hub: hub)
        try store.transaction {
            try store.run("INSERT INTO chats(id,title,model,created,updated,fetched) VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN title ELSE excluded.title END, model=excluded.model, updated=max(updated,excluded.updated), fetched=max(fetched,excluded.fetched)",
                          [id, title, Pricing.normalize(model), created ?? 0, updated, updated])
            try store.run("DELETE FROM chat_turns WHERE chat=?", [id])
            for t in turns {
                try store.run("INSERT OR REPLACE INTO chat_turns VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                              [t.id, id, t.ts, t.model, t.calls, t.usage.input, t.usage.output, t.usage.cacheRead, t.usage.cacheWrite5m + t.usage.cacheWrite1h, t.usage.webSearches, t.cost])
            }
        }
    }

    /// Updates titles and other metadata only. fetched = 0 until the transcript has been read.
    public static func chatList(_ items: [[String: Any]], store: Store) throws {
        for c in items {
            guard let id = c["uuid"] as? String else { continue }
            try store.run("INSERT INTO chats VALUES(?,?,?,?,?,0,?) ON CONFLICT(id) DO UPDATE SET session=coalesce(excluded.session,session), title=excluded.title, model=excluded.model, created=excluded.created, updated=max(updated,excluded.updated)",
                          [id, c["name"] as? String ?? "", Pricing.normalize(c["model"] as? String ?? ""), JSONLScanner.parseDate(c["created_at"] as? String) ?? 0, JSONLScanner.parseDate(c["updated_at"] as? String) ?? 0,
                           (c["workspace_session_id"] as? String).map(sessionKey)])
        }
    }

    // MARK: Claude Code in the cloud

    /// Session ids come with the prefix session_ or cse_; the rest is the same.
    public static func sessionKey(_ id: String) -> String { id.split(separator: "_").last.map(String.init) ?? id }

    public static func cloudList(_ items: [[String: Any]], store: Store) throws {
        for s in items {
            guard let id = s["id"] as? String else { continue }
            let kind = s["environment_kind"] as? String ?? ""
            try store.run("INSERT INTO cloud VALUES(?,?,?,?,?,0) ON CONFLICT(id) DO UPDATE SET title=excluded.title, kind=excluded.kind, created=excluded.created, updated=max(updated,excluded.updated)",
                          [sessionKey(id), s["title"] as? String ?? "", kind, JSONLScanner.parseDate(s["created_at"] as? String) ?? 0, JSONLScanner.parseDate(s["updated_at"] as? String) ?? 0])
            if kind != "bridge" { try sessionUsage(session: id, metadata: s["external_metadata"] as? [String: Any], at: Int(Date().timeIntervalSince1970 * 1000), store: store) }
        }
    }

    /// The running total in the session metadata (external_metadata.usage). Stored when it changes.
    @discardableResult
    public static func sessionUsage(session id: String, metadata x: [String: Any]?, at ts: Int, anchor: Int? = nil, store: Store) throws -> Bool {
        guard let u = x?["usage"] as? [String: Any], let cost = dbl(u["cost_usd"]) else { return false }
        let key = sessionKey(id), tokens = ["input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"].reduce(0) { $0 + int(u[$1]) }
        var last: (cost: Double, anchor: Int?)?
        try store.run("SELECT cost,anchor FROM session_usage WHERE session=? ORDER BY ts DESC LIMIT 1", [key]) { last = ($0.double(0), $0.optDouble(1).map { Int($0) }) }
        // An unchanged total was true when it was first seen, and nothing learned since then can move that
        if let last, abs(last.cost - cost) < 1e-9, last.anchor != nil || anchor == nil { return true }
        try store.run("INSERT OR REPLACE INTO session_usage VALUES(?,?,?,?,?)", [key, ts, cost, tokens, anchor])
        return true
    }

    /// One look at a background session: the official total, and the single calls since the last look.
    ///
    /// The total only moves when a round ends or a new worker takes over, and a round can run for hours with many subagents. Until then the calls
    /// fill the gap. Adding them up at list price came within 1% of what Claude reported afterwards for 489 calls (December 2026).
    /// `events` go back from `now` to `oldest`; 0 means to the very beginning.
    public static func session(_ id: String, metadata: [String: Any]?, running: Bool, events: [[String: Any]], oldest: Int, at now: Int, store: Store) throws {
        let key = sessionKey(id)
        var from = Int.max, to = 0, mark = 0, settled = 0
        try store.run("SELECT seen_from,seen_to,mark FROM session_state WHERE session=?", [key]) { (from, to, mark) = ($0.int(0), $0.int(1), $0.int(2)) }
        try store.run("SELECT COALESCE(MAX(anchor),0) FROM session_usage WHERE session=?", [key]) { settled = $0.int(0) }
        try store.transaction {
            var newest = to, calls = 0
            for e in events {
                guard let ts = JSONLScanner.parseDate((e["created_at"] ?? e["timestamp"]) as? String), ts > to else { continue }
                newest = max(newest, ts)
                switch e["type"] as? String {
                case "result": if ts <= now { mark = max(mark, ts) }
                case "system": if e["subtype"] as? String == "init", ts <= now { mark = max(mark, ts) }
                case "assistant":
                    // A message arrives in pieces, one event per block, each with the usage known at that time
                    guard let m = e["message"] as? [String: Any], let mid = m["id"] as? String, let raw = m["usage"] as? [String: Any], let model = m["model"] as? String else { continue }
                    let u = JSONLScanner.parseUsage(raw)
                    guard u.promptTokens > 0 else { continue }
                    calls += 1
                    try store.run("""
                        INSERT INTO session_calls VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET ts=min(ts,excluded.ts), out=max(out,excluded.out), txt=txt+excluded.txt,
                        inp=max(inp,excluded.inp), cr=max(cr,excluded.cr), cw5=max(cw5,excluded.cw5), cw1=max(cw1,excluded.cw1), ws=max(ws,excluded.ws)
                        """, [mid, key, ts, Pricing.normalize(model), u.input, u.output, ChatEstimator.tokens(any: m["content"]), u.cacheRead, u.cacheWrite5m, u.cacheWrite1h, u.webSearches])
                default: break
                }
            }
            if calls > 0, oldest > to || from == .max { from = oldest }
            // While a round runs, the total is as old as the start of the round. Otherwise it is up to date
            try sessionUsage(session: key, metadata: metadata, at: now, anchor: running && mark > settled ? mark : now, store: store)
            try store.run("INSERT OR REPLACE INTO session_state VALUES(?,?,?,?,?,?)", [key, now, running, from, newest, mark])
        }
    }

    /// result events carry a running cost at list price (costBasis = list). Store the running value and take differences when reporting:
    /// then it does not matter if the cache delivers the second half first and the service fills in the first half later.
    public static func cloudEvents(session id: String, events: [[String: Any]], fetched: Int, chat: Bool = false, store: Store) throws {
        let key = sessionKey(id)
        // Remote Control sessions really run on some computer. If it was this one, the logs already have them: skip.
        for e in events where !chat && e["type"] as? String == "assistant" {
            guard let mid = (e["message"] as? [String: Any])?["id"] as? String else { continue }
            var dup = false
            try store.run("SELECT 1 FROM usage WHERE id=?", [mid]) { _ in dup = true }
            if dup { try store.run("DELETE FROM cloud_results WHERE session=?", [key]); try store.run("INSERT INTO cloud VALUES(?,'','bridge',0,0,?) ON CONFLICT(id) DO UPDATE SET kind='bridge', fetched=excluded.fetched", [key, fetched]); return }
        }
        var lastTS = 0
        try store.transaction {
            for e in events {
                if let t = JSONLScanner.parseDate((e["created_at"] ?? e["timestamp"]) as? String) { lastTS = t }
                // Cloud events also report the account limits, which fills the gaps between desktop samples
                if e["type"] as? String == "rate_limit_event", lastTS > 0, let w = (e["rate_limit_info"] as? [String: Any])?["unifiedWindows"] as? [String: Any],
                   let d = w["seven_day"] as? [String: Any], let u = dbl(d["utilization"]) {
                    let f = w["five_hour"] as? [String: Any]
                    try store.run("INSERT OR IGNORE INTO quota(ts,five,five_reset,week,week_reset,origin) VALUES(?,?,?,?,?,'cloud')",
                                  [lastTS, dbl(f?["utilization"]).map { $0 * 100 }, dbl(f?["resetsAt"]).map { Int($0) * 1000 }, (u * 100).rounded(), dbl(d["resetsAt"]).map { Int($0) * 1000 }])
                }
                guard e["type"] as? String == "result", let mu = e["modelUsage"] as? [String: Any] else { continue }
                let ts = JSONLScanner.parseDate((e["created_at"] ?? e["timestamp"]) as? String) ?? lastTS
                guard ts > 0 else { continue }
                let since = e["model_usage_since_last_result"] as? [String: Any]
                for (model, raw) in mu {
                    guard let x = raw as? [String: Any], let cost = dbl(x["costUSD"]) else { continue }
                    let s = since?[model] as? [String: Any]
                    try store.run("INSERT OR REPLACE INTO cloud_results VALUES(?,?,?,?,?,?,?,?,?)",
                                  [key, ts, Pricing.normalize(model), cost, dbl(s?["costUSD"]) ?? (since == nil ? nil : 0), int(x["inputTokens"]), int(x["outputTokens"]), int(x["cacheReadInputTokens"]), int(x["cacheCreationInputTokens"])])
                }
            }
            if !chat { try store.run("INSERT INTO cloud VALUES(?,'','',0,?,?) ON CONFLICT(id) DO UPDATE SET fetched=max(fetched,excluded.fetched)", [key, fetched, fetched]) }
        }
    }
}
