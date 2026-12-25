import Foundation

public enum Provider: String, CaseIterable, Sendable { case claude = "Claude", codex = "Codex", antigravity = "Antigravity" }

public enum Source: String, CaseIterable, Sendable {
    case code, cloud, chat, cowork, device, other, codex, codexOther, antigravity
    public var provider: Provider { switch self { case .codex, .codexOther: .codex; case .antigravity: .antigravity; default: .claude } }
    public var title: String {
        switch self { case .code: "Claude Code"; case .cloud: "Claude Code in the cloud"; case .chat: "Chat"; case .cowork: "Cowork"; case .device: "Other computers"; case .other, .codexOther: "Other devices"; case .codex: "Codex"; case .antigravity: "Antigravity" }
    }
}

/// What 1% of the weekly limit is worth in dollars. The service weighs Fable differently from other models (about 2-3x), hence two groups.
public struct Rate: Sendable {
    public var fable: Double, other: Double
    /// Leave-one-out error in points of the weekly limit
    public var error: Double
    public var samples: Int
    static func isFable(_ m: String) -> Bool { m.contains("fable") || m.contains("mythos") }
    public func percent(_ cost: Double, _ model: String) -> Double { cost / (Rate.isFable(model) ? fable : other) }
}

/// A stretch in which the weekly limit only grows. A weekly or manual reset starts a new one.
public struct Epoch: Sendable {
    public var start: Int; public var end: Int
    public var week: Double
    /// After a regular weekly reset the shares start at 0. After a manual reset, only increments from the first sample on are known.
    public var base: Int; public var baseCode = 0.0, baseChat = 0.0, baseCowork = 0.0
    /// Stretches without a split by product only have a total; count increments from the first sample on
    public var firstTS: Int; public var firstWeek: Double
    public var baseFable: Double?, shareFable: Double?
    public var shareCode: Double?, shareChat: Double?, shareCowork: Double?, shareOther: Double?
}

public struct Point: Sendable {
    public var ts: Int; public var source: Source; public var model: String; public var cost: Double; public var tokens: Int; public var exact: Bool; public var chat: String?
    public init(ts: Int, source: Source, model: String, cost: Double, tokens: Int, exact: Bool = true, chat: String? = nil) { self.ts = ts; self.source = source; self.model = model; self.cost = cost; self.tokens = tokens; self.exact = exact; self.chat = chat }
}

public struct ChatRow: Sendable, Identifiable {
    public var id: String; public var title: String; public var cost: Double; public var exact: Bool
    public init(id: String, title: String, cost: Double, exact: Bool) { self.id = id; self.title = title; self.cost = cost; self.exact = exact }
}

public struct Snapshot: Sendable {
    public var points: [Point] = []
    public var rate: Rate?
    public var epochs: [Epoch] = []
    public var chatsTotal = 0, chatsFetched = 0
    public var unpricedModels: [String] = []
    public var five: Double?, fiveReset: Int?, week: Double?, weekReset: Int?, quotaAt: Int?
    /// Smallest usage on other devices that each stretch can tell apart (end, dollars)
    public var otherFloor: [(ts: Int, cost: Double)] = []
    public var cloudTotal = 0, cloudFetched = 0
    public var codex = CodexStatus()
    public var antigravity = AntigravityStatus()
    public var antigravityUnpriced: [String] = []
    public init() {}

    /// Time of the earliest record; the all-time total starts here
    public func earliest(_ keep: (Source) -> Bool) -> Int? { points.reduce(nil) { keep($1.source) && $1.cost > 0 ? min($0 ?? .max, $1.ts) : $0 } }
    /// The estimated part
    public func estimated(from: Int, source: Source) -> Double { points.reduce(0) { $1.ts >= from && $1.source == source && !$1.exact ? $0 + $1.cost : $0 } }
    public func total(from: Int, to: Int = .max, source: Source? = nil) -> Double { points.reduce(0) { $1.ts >= from && $1.ts < to && (source == nil || $1.source == source) ? $0 + $1.cost : $0 } }
}

public enum Report {
    public static func build(_ store: Store, now: Int = Int(Date().timeIntervalSince1970 * 1000)) throws -> Snapshot {
        var s = Snapshot()

        // This Mac, in 5-minute buckets. Coarser ones would put spending on the wrong side of a limit sample and skew the rate
        try store.run("SELECT CAST(AVG(ts) AS INTEGER), source, model, SUM(cost), SUM(inp+out+cr+cw5+cw1), SUM(cost IS NULL) FROM usage GROUP BY ts/300000, source, model") { r in
            let src = Source(rawValue: r.string(1)) ?? .code
            s.points.append(Point(ts: r.int(0), source: src, model: r.string(2), cost: r.double(3), tokens: r.int(4)))
            if r.int(5) > 0, !s.unpricedModels.contains(r.string(2)) { s.unpricedModels.append(r.string(2)) }
        }
        let (sessions, covered) = try sessionPoints(store)
        s.points += sessions
        let exact = s.points.filter { $0.source != .chat }.sorted { $0.ts < $1.ts }

        let samples = try quotaSamples(store)
        s.epochs = epochs(samples)
        if let q = samples.last {
            s.quotaAt = q.ts; s.week = q.week
            // History samples from the desktop app have no reset time; use the latest one that does
            if let f = samples.last(where: { $0.fiveReset != nil }), f.fiveReset! > now { s.five = q.five ?? f.five; s.fiveReset = f.fiveReset }
            s.weekReset = samples.last(where: { $0.weekReset != nil })?.weekReset
        }
        // Estimate only the chats without an official number
        var turns: [(ts: Int, model: String, cost: Double, tokens: Int, chat: String)] = []
        try store.run("SELECT ts,model,cost,inp+out+cr+cw,chat FROM chat_turns ORDER BY ts") { if !covered.contains($0.string(4)) { turns.append(($0.int(0), $0.string(1), $0.double(2), $0.int(3), $0.string(4))) } }
        let raw = turns.map { (ts: $0.ts, cost: $0.cost) } + sessions.filter { $0.source == .chat }.map { (ts: $0.ts, cost: $0.cost) }
        s.rate = rate(samples, exact, raw)

        try store.run("SELECT COUNT(*), SUM(fetched>=updated-1000) FROM chats") { s.chatsTotal = $0.int(0); s.chatsFetched = $0.int(1) }
        var scaled = [Int: Double]()
        if let r = s.rate {
            // Signed out there is no official cost. Where the service splits the limit by product, trust that share and let the transcript only decide the distribution
            for e in s.epochs {
                guard let end = e.shareChat, !sessions.contains(where: { $0.source == .chat && $0.ts > e.base && $0.ts <= e.end }) else { continue }
                let share = end - e.baseChat
                guard share >= 1 else { continue }
                let idx = turns.indices.filter { turns[$0].ts > e.base && turns[$0].ts <= e.end }
                let pct = idx.reduce(0) { $0 + r.percent(turns[$1].cost, turns[$1].model) }
                if pct > 0.1 { for i in idx { scaled[i] = share / pct } }
                else {
                    // No transcript at all: the Fable share minus Fable on this Mac and in the cloud is what chats used
                    let mine = exact.reduce(0) { $1.ts > e.base && $1.ts <= e.end && Rate.isFable($1.model) ? $0 + r.percent($1.cost, $1.model) : $0 }
                    let f = e.shareFable.flatMap { x in e.baseFable.map { min(share, max(0, x - $0 - mine)) } } ?? 0
                    var names: [Bool: String] = [:]
                    try store.run("SELECT model FROM chats WHERE model<>'' ORDER BY updated") { names[Rate.isFable($0.string(0))] = $0.string(0) }
                    for (pct, isF) in [(f, true), (share - f, false)] where pct > 0.05 {
                        s.points.append(Point(ts: e.end, source: .chat, model: names[isF] ?? "", cost: pct * (isF ? r.fable : r.other), tokens: 0, exact: false))
                    }
                }
            }
        }
        for (i, t) in turns.enumerated() { s.points.append(Point(ts: t.ts, source: .chat, model: t.model, cost: t.cost * (scaled[i] ?? 1), tokens: t.tokens, exact: false, chat: t.chat)) }

        // Other devices: the account limit minus what this Mac, the cloud and chats explain
        if let r = s.rate {
            func used(_ a: Int, _ b: Int, _ keep: (Source) -> Bool) -> (pct: Double, cost: Double) {
                s.points.reduce((0, 0)) { $1.ts > a && $1.ts <= b && keep($1.source) ? ($0.0 + r.percent($1.cost, $1.model), $0.1 + $1.cost) : $0 }
            }
            // loose: points converted from cloud and chat usage at the local rate. Their real rate differs by up to a third or a half
            func check(_ share: Double, _ m: (pct: Double, cost: Double), _ end: Int, floor: Double, loose: Double) {
                let gap = share - m.pct, limit = max(floor, 0.12 * share) + 0.5 * loose
                // The models on the other computer are unknown, so use the average rate of this stretch
                let price = m.pct > 1 ? m.cost / m.pct : r.other
                s.otherFloor.append((end, limit * price))
                // Percentages are rounded and the fit has an error; ignore gaps below this line
                if gap > limit { s.points.append(Point(ts: end, source: .other, model: "", cost: gap * price, tokens: 0, exact: false)) }
            }
            for e in s.epochs {
                if let code = e.shareCode {
                    check(code - e.baseCode, used(e.base, e.end) { $0 == .code || $0 == .cloud || $0 == .device }, e.end, floor: 0.5, loose: used(e.base, e.end) { $0 == .cloud }.pct)
                    let cw = (e.shareCowork ?? 0) - e.baseCowork
                    if cw > 0.5 { check(cw, used(e.base, e.end) { $0 == .cowork }, e.end, floor: 0.5, loose: 0) }
                } else if e.week - e.firstWeek >= 3 {
                    check(e.week - e.firstWeek, used(e.firstTS, e.end) { _ in true }, e.end, floor: 2, loose: used(e.firstTS, e.end) { $0 == .cloud || $0 == .chat }.pct)
                }
            }
        }
        try store.run("SELECT COUNT(*), SUM(fetched>=updated-1000) FROM cloud WHERE kind<>'bridge'") { s.cloudTotal = $0.int(0); s.cloudFetched = $0.int(1) }
        // Codex joins after Claude is done, so neither affects the other
        let (cx, status) = try CodexReport.build(store, now: now)
        s.points += cx; s.codex = status
        try store.run("SELECT ts,model,cost,inp+cached+out FROM ag_usage") { s.points.append(Point(ts: $0.int(0), source: .antigravity, model: $0.string(1), cost: $0.double(2), tokens: $0.int(3))) }
        try store.run("SELECT DISTINCT model FROM ag_usage WHERE cost IS NULL") { s.antigravityUnpriced.append($0.string(0)) }
        s.antigravity = try AntigravityQuota.status(store, now: now)
        return s
    }

    /// Claude Code in the cloud and newer chats share one kind of background session, and both costs are official running totals.
    ///
    /// The totals in result events cover the whole session, so each difference belongs to the time between two of them. The total in the metadata
    /// counts where it is larger: it also covers rounds that ended without a result. Within such a stretch the cost follows the single calls, or the
    /// replayed transcript from before the app started to collect calls. Calls after the last official total are added at list price, as an estimate.
    static func sessionPoints(_ store: Store) throws -> (points: [Point], chats: Set<String>) {
        struct R { var ts: Int; var cum: Double; var since: Double?; var tok: Int }
        struct Call { var ts: Int; var model: String; var cost: Double; var tok: Int }
        struct Total { var ts: Int; var cost: Double; var tok: Int; var known: Bool }
        struct S { var chat: String?; var model = ""; var created = 0; var updated = 0; var results: [String: [R]] = [:]; var totals: [Total] = []; var from = Int.max; var calls: [Call] = []; var weights: [Call] = [] }
        var all: [String: S] = [:]
        try store.run("SELECT id,created,updated FROM cloud WHERE kind<>'bridge'") { all[$0.string(0)] = S(created: $0.int(1), updated: $0.int(2)) }
        try store.run("SELECT session,id,model,created,updated FROM chats WHERE session<>''") { all[$0.string(0)] = S(chat: $0.string(1), model: $0.string(2), created: $0.int(3), updated: $0.int(4)) }
        try store.run("SELECT session,model,ts,cum,since,inp+out+cr+cw FROM cloud_results ORDER BY session,model,ts") { all[$0.string(0), default: S()].results[$0.string(1), default: []].append(R(ts: $0.int(2), cum: $0.double(3), since: $0.optDouble(4), tok: $0.int(5))) }
        try store.run("SELECT session,ts,cost,tokens,anchor FROM session_usage ORDER BY ts") { r in
            let k = r.string(0), x = Total(ts: r.optDouble(4).map { Int($0) } ?? r.int(1), cost: r.double(2), tok: r.int(3), known: !r.isNull(4))
            // Smaller: it started over. Equal: the row that knows its time wins
            guard var t = all[k]?.totals else { return }
            if let last = t.last, x.cost < last.cost + 1e-9 { if x.known, x.cost > last.cost - 1e-9 { t[t.count - 1] = x } } else { t.append(x) }
            all[k]!.totals = t
        }
        try store.run("SELECT session,seen_from FROM session_state") { all[$0.string(0)]?.from = $0.int(1) }
        try store.run("SELECT session,ts,model,inp,out,txt,cr,cw5,cw1,ws FROM session_calls ORDER BY ts") { r in
            let u = TokenUsage(input: r.int(3), output: max(r.int(4), Int(r.double(5))), cacheRead: r.int(6), cacheWrite5m: r.int(7), cacheWrite1h: r.int(8), webSearches: r.int(9))
            all[r.string(0)]?.calls.append(Call(ts: r.int(1), model: r.string(2), cost: Pricing.cost(model: r.string(2), usage: u) ?? 0, tok: u.total))
        }
        let byChat = Dictionary(all.compactMap { k, v in v.chat.map { ($0, k) } }, uniquingKeysWith: { a, _ in a })
        try store.run("SELECT chat,ts,model,cost FROM chat_turns ORDER BY ts") { r in
            if let k = byChat[r.string(0)], r.int(1) < all[k]!.from { all[k]!.weights.append(Call(ts: r.int(1), model: r.string(2), cost: r.double(3), tok: 0)) }
        }

        var out: [Point] = [], covered = Set<String>()
        for var s in all.values where !s.results.isEmpty || !s.totals.isEmpty || !s.calls.isEmpty {
            s.weights += s.calls.filter { $0.ts >= s.from }
            let source: Source = s.chat == nil ? .cloud : .chat
            if let c = s.chat { covered.insert(c) }
            func add(_ ts: Int, _ model: String, _ cost: Double, _ tok: Int, exact: Bool = true) { if cost > 0 { out.append(Point(ts: ts, source: source, model: model, cost: cost, tokens: max(0, tok), exact: exact, chat: s.chat)) } }
            func work(_ a: Int, _ b: Int) -> [Call] { s.weights.filter { $0.ts > a && $0.ts <= b } }
            /// Without a model, every call keeps its own
            func spread(_ a: Int, _ b: Int, _ model: String?, _ cost: Double, _ tok: Int) {
                let w = work(a, b), sum = w.reduce(0) { $0 + $1.cost }
                if sum > 0 { for x in w { add(x.ts, model ?? x.model, cost * x.cost / sum, Int(Double(tok) * x.cost / sum)) }; return }
                guard a > 0, a < b else { return add(b, model ?? s.model, cost, tok) }
                let n = max(1, (b - a) / 3_600_000)
                for i in 1...n { add(a + (b - a) * i / n, model ?? s.model, cost / Double(n), tok / n) }
            }
            // A round can run for hours or past midnight, so do not book it all at the end where something tells how it went
            func settle(_ a: Int, _ b: Int, _ model: String, _ cost: Double, _ tok: Int) { if work(a, b).isEmpty { add(b, model, cost, tok) } else { spread(a, b, model, cost, tok) } }
            var settled = 0.0, settledTok = 0, last = 0, most = 0.0
            for (model, list) in s.results {
                var prev: R?, sum = 0.0
                for r in list {
                    if let p = prev {
                        let reset = r.cum < p.cum - 1e-9
                        settle(p.ts, r.ts, model, reset ? r.cum : r.cum - p.cum, reset ? r.tok : r.tok - p.tok); sum += reset ? r.cum : r.cum - p.cum
                    } else {
                        let now = min(r.since ?? r.cum, r.cum), early = r.cum - now, share = r.cum > 0 ? now / r.cum : 0
                        // Nothing is known before the first result. Chats have a transcript to go by; other sessions book the last round at its end
                        if s.chat != nil || s.from == 0 { spread(0, r.ts, model, r.cum, r.tok); sum += r.cum; prev = r; continue }
                        add(r.ts, model, now, Int(Double(r.tok) * share)); if early > 0.005 { spread(s.created, r.ts, model, early, Int(Double(r.tok) * (1 - share))) }
                        sum += r.cum
                    }
                    prev = r
                }
                settled += sum; settledTok += prev?.tok ?? 0; last = max(last, prev?.ts ?? 0)
                if s.chat == nil, sum > most { most = sum; s.model = model }
            }
            let active = max(s.updated, s.calls.last?.ts ?? 0)
            for t in s.totals {
                if t.cost > settled + 0.005 {
                    // The total may have been read long after the work was done
                    let start = max(last, last == 0 ? s.created : last), end = max(start + 1, t.ts > start ? min(t.ts, active) : active)
                    spread(start, end, nil, t.cost - settled, t.tok - settledTok); settled = t.cost; settledTok = t.tok; last = end
                }
                if t.known { last = max(last, t.ts) }
            }
            for c in s.calls where c.ts > last { add(c.ts, c.model, c.cost, c.tok, exact: false) }
        }
        return (out, covered)
    }

    // MARK: Limits

    struct Q { var ts: Int; var five: Double?; var fiveReset: Int?; var week: Double; var weekReset: Int?; var start: Int?; var code: Double?; var chat: Double?; var cowork: Double?; var other: Double?; var fable: Double? }

    static func quotaSamples(_ store: Store) throws -> [Q] {
        var a: [Q] = []
        try store.run("SELECT ts,five,five_reset,week,week_reset,week_start,share_code,share_chat,share_cowork,share_other,fable FROM quota ORDER BY ts") { r in
            func i(_ c: Int32) -> Int? { r.isNull(c) ? nil : r.int(c) }
            a.append(Q(ts: r.int(0), five: r.optDouble(1), fiveReset: i(2), week: r.double(3), weekReset: i(4), start: i(5), code: r.optDouble(6), chat: r.optDouble(7), cowork: r.optDouble(8), other: r.optDouble(9), fable: r.optDouble(10)))
        }
        return a
    }

    /// A drop, a new reset time or a long gap all mean that a new stretch has begun.
    static func breaks(_ a: Q, _ b: Q) -> Bool {
        if b.week < a.week - 1.5 || b.ts - a.ts > 3 * 86_400_000 { return true }
        if let x = a.weekReset, b.ts > x { return true }
        return false
    }

    static func epochs(_ q: [Q]) -> [Epoch] {
        var out: [Epoch] = []
        for (i, s) in q.enumerated() {
            if i == 0 || breaks(q[i - 1], s) { let t = i == 0 ? s.ts : q[i - 1].ts; out.append(Epoch(start: t, end: s.ts, week: s.week, base: 0, firstTS: s.ts, firstWeek: s.week)) }
            var e = out.removeLast(); e.end = s.ts; e.week = s.week
            if let code = s.code {
                if e.shareCode == nil {
                    if let t = s.start, t >= e.start { e.start = t; e.base = t; e.baseFable = 0 }
                    else { e.base = s.ts; e.baseCode = code; e.baseChat = s.chat ?? 0; e.baseCowork = s.cowork ?? 0; e.baseFable = s.fable }
                }
                e.shareCode = code; e.shareChat = s.chat; e.shareCowork = s.cowork; e.shareOther = s.other; e.shareFable = s.fable ?? e.shareFable
            }
            out.append(e)
        }
        return out
    }

    /// Least squares on "limit increase = Fable cost / x + other cost / y". Samples are merged to at least 3 points first to reduce rounding error.
    /// Intervals with noticeable chat usage are left out. Intervals with another computer mixed in become outliers, which are removed by residual before a second fit.
    static func rate(_ q: [Q], _ exact: [Point], _ turns: [(ts: Int, cost: Double)]) -> Rate? {
        struct Row { var d: Double; var f = 0.0; var o = 0.0 }
        var rows: [Row] = []
        guard var a = q.first else { return nil }
        var last = a
        for x in q.dropFirst() {
            defer { last = x }
            if breaks(last, x) { a = x; continue }
            guard x.week - a.week >= 3 else { continue }
            defer { a = x }
            var r = Row(d: x.week - a.week)
            if let c0 = a.code, let c1 = x.code { r.d = c1 - c0 }
            do {
                // Cloud sessions and chats cost clearly more dollars per 1% than this Mac and would skew the rate
                let chat = turns.reduce(0) { $1.ts > a.ts && $1.ts <= x.ts ? $0 + $1.cost : $0 }
                let mine = exact.reduce(0) { $1.ts > a.ts && $1.ts <= x.ts && $1.source != .cloud ? $0 + $1.cost : $0 }
                let cloud = exact.reduce(0) { $1.ts > a.ts && $1.ts <= x.ts && $1.source == .cloud ? $0 + $1.cost : $0 }
                if cloud + (x.code == nil || a.code == nil ? chat : 0) > 0.1 * mine { continue }
            }
            for p in exact where p.ts > a.ts && p.ts <= x.ts && p.source != .cowork { if Rate.isFable(p.model) { r.f += p.cost } else { r.o += p.cost } }
            if r.d >= 2, r.f + r.o > 5 { rows.append(r) }
        }
        func solve(_ R: [Row]) -> (Double, Double)? {
            let a = R.reduce(0) { $0 + $1.f * $1.f }, b = R.reduce(0) { $0 + $1.f * $1.o }, c = R.reduce(0) { $0 + $1.o * $1.o }
            let e = R.reduce(0) { $0 + $1.f * $1.d }, f = R.reduce(0) { $0 + $1.o * $1.d }, det = a * c - b * b
            if det > 1e-6 * a * c, a > 0, c > 0 { let x = (c * e - b * f) / det, y = (a * f - b * e) / det; if x > 0, y > 0 { return (x, y) } }
            // With only one kind of model the two cannot be told apart, so both get the same value
            let s = R.reduce(0) { $0 + ($1.f + $1.o) * ($1.f + $1.o) }, t = R.reduce(0) { $0 + ($1.f + $1.o) * $1.d }
            return s > 0 && t > 0 ? (t / s, t / s) : nil
        }
        guard rows.count >= 5, let k0 = solve(rows) else { return nil }
        let res = rows.map { k0.0 * $0.f + k0.1 * $0.o - $0.d }, mad = res.map(abs).sorted()[res.count / 2]
        let kept = zip(rows, res).filter { abs($0.1) <= max(2, 4 * mad) }.map(\.0)
        guard kept.count >= 5, let k = solve(kept) else { return nil }
        var err = 0.0, n = 0.0
        for i in kept.indices { var R = kept; let r = R.remove(at: i); if let j = solve(R) { let e = j.0 * r.f + j.1 * r.o - r.d; err += e * e; n += 1 } }
        return Rate(fable: 1 / k.0, other: 1 / k.1, error: (err / max(1, n)).squareRoot(), samples: kept.count)
    }

    public static func topChats(_ store: Store, _ s: Snapshot, from: Int, limit: Int = 8) throws -> [ChatRow] {
        var sum: [String: (cost: Double, exact: Bool)] = [:], title: [String: String] = [:]
        for p in s.points where p.ts >= from { if let c = p.chat { let o = sum[c] ?? (0, true); sum[c] = (o.cost + p.cost, o.exact && p.exact) } }
        try store.run("SELECT id,title FROM chats") { title[$0.string(0)] = $0.string(1) }
        return sum.sorted { $0.value.cost > $1.value.cost }.prefix(limit).map { ChatRow(id: $0.key, title: title[$0.key] ?? "", cost: $0.value.cost, exact: $0.value.exact) }
    }
}
