import Foundation

public struct CodexStatus: Sendable {
    public var week: Double?, weekReset: Int?, five: Double?, fiveReset: Int?, credits: Double?
    /// Models used in the last 30 days that have no public price
    public var unpriced: [String] = []
}

enum CodexReport {
    static let day = 86_400_000

    static func build(_ store: Store, now: Int) throws -> ([Point], CodexStatus) {
        var out: [Point] = [], st = CodexStatus()
        try store.run("SELECT CAST(AVG(ts) AS INTEGER), model, SUM(cost), SUM(inp+out) FROM cx_usage GROUP BY ts/300000, model") {
            out.append(Point(ts: $0.int(0), source: .codex, model: $0.string(1), cost: $0.double(2), tokens: $0.int(3)))
        }
        try store.run("SELECT DISTINCT model FROM cx_usage WHERE cost IS NULL AND ts>?", [now - 30 * day]) { st.unpriced.append($0.string(0)) }
        try store.run("SELECT week,week_reset,five,five_reset,credits FROM cx_quota ORDER BY ts DESC LIMIT 1") {
            st.credits = $0.optDouble(4)
            if !$0.isNull(1), $0.int(1) > now { st.week = $0.optDouble(0); st.weekReset = $0.int(1) }
            if !$0.isNull(3), $0.int(3) > now { st.five = $0.optDouble(2); st.fiveReset = $0.int(3) }
        }
        out += try elsewhere(store, now: now)
        return (out, st)
    }

    /// The account total of a day minus what the local logs explain is usage on other computers and in the cloud.
    /// With a ChatGPT sign-in there is an official percentage per day, which `Rate` turns into dollars. Other days only have a token count: they are priced at
    /// this Mac's average over the 15 days around them, times the ratio of both methods where they overlap, because other devices may use cheaper models or more cache.
    /// Neither includes the long-context surcharge. The official percentages leave it out, and nothing shows whether other devices made such requests.
    static func elsewhere(_ store: Store, now: Int) throws -> [Point] {
        var mine: [Int: Local] = [:], account: [Int: Double] = [:], share: [Int: [String: Double]] = [:]
        try store.run("SELECT ts/?, model, SUM(inp+out), SUM(base) FROM cx_usage GROUP BY 1,2", [day]) {
            mine[$0.int(0), default: Local()].tok += $0.double(2); mine[$0.int(0)]!.base[$0.string(1)] = $0.double(3)
        }
        try store.run("SELECT day,tokens FROM cx_days") { account[$0.int(0)] = $0.double(1) }
        try store.run("SELECT day,model,pct FROM cx_share") { share[$0.int(0), default: [:]][$0.string(1)] = $0.double(2) }
        func price(_ days: some Sequence<Int>) -> Double? {
            let s = days.reduce((0.0, 0.0)) { a, d in mine[d].map { (a.0 + $0.tok, a.1 + $0.cost) } ?? a }
            return s.0 >= 50_000_000 ? s.1 / s.0 : nil
        }
        let overall = price(mine.keys), rate = Rate(share.mapValues { $0.values.reduce(0, +) }, account, mine)
        var official: [(d: Int, gap: Double, cost: Double, models: [String: Double], capped: Bool)] = [], rough: [(d: Int, gap: Double, cost: Double)] = [], both = (new: 0.0, old: 0.0)
        for (d, total) in account {
            let gap = total - (mine[d]?.tok ?? 0)
            // Requests around midnight may land on different days on either side, so ignore small gaps
            guard gap > max(0.03 * total, 1_000_000) else { continue }
            let old = (price(d - 15...d + 15) ?? overall).map { $0 * gap }
            if let r = rate.dollars(d) {
                let cost = max(0, r.usd - (mine[d]?.cost ?? 0)), sum = share[d]!.values.reduce(0, +)
                let left = share[d]!.mapValues { $0 / sum * r.usd }.merging(mine[d]?.base ?? [:]) { max(0, $0 - $1) }.filter { share[d]![$0.key] != nil }
                official.append((d, gap, cost, left, r.capped))
                if let old, !r.capped { both.new += cost; both.old += old }
            } else if let old { rough.append((d, gap, old)) }
        }
        let fix = both.old > 0 ? both.new / both.old : 1
        var out: [Point] = []
        // The service only knows UTC days. Spread them over the hours so they map to local dates properly
        func add(_ d: Int, _ model: String, _ cost: Double, _ tokens: Double, _ exact: Bool) {
            let hours = max(1, min(24, (now - d * day) / 3_600_000 + 1))
            for h in 0..<hours { out.append(Point(ts: d * day + h * 3_600_000, source: .codexOther, model: model, cost: cost / Double(hours), tokens: Int(tokens) / hours, exact: exact)) }
        }
        for x in official {
            let sum = x.models.values.reduce(0, +)
            for (m, v) in x.models where sum > 0 && v > 0.001 * sum { add(x.d, m, x.cost * v / sum, x.gap * v / sum, !x.capped) }
        }
        for x in rough { add(x.d, "", x.cost * fix, x.gap, false) }
        return out
    }

    struct Local { var tok = 0.0; var base: [String: Double] = [:]; var cost: Double { base.values.reduce(0, +) } }

    /// Dollars per 1% of the official daily percentage, without the long-context surcharge. OpenAI does not publish it, and it changes with plans and limits.
    /// Days on which nearly all usage was on this Mac are known on both sides and calibrate it. A jump of more than 1.6x starts a new stretch, and the border is
    /// the day between two calibrations where the tokens per 1% jump the most.
    struct Rate {
        private var starts: [Int] = [], k: [Double] = []
        private let pct: [Int: Double], account: [Int: Double]
        private let usable: [Int]
        init(_ pct: [Int: Double], _ account: [Int: Double], _ mine: [Int: Local]) {
            self.pct = pct; self.account = account
            usable = pct.filter { $0.value >= 0.25 && $0.value < 99.5 && (account[$0.key] ?? 0) > 0 }.keys.sorted()
            var parts: [(first: Int, last: Int, usd: Double, pct: Double)] = []
            for d in usable {
                guard let m = mine[d], case let s = m.tok / account[d]!, s >= 0.85, m.cost > 0 else { continue }
                let usd = m.cost / min(1, s), p = pct[d]!
                if let l = parts.last, case let r = (usd / p) / (l.usd / l.pct), r > 1 / 1.6, r < 1.6 { parts[parts.count - 1] = (l.first, d, l.usd + usd, l.pct + p) } else { parts.append((d, d, usd, p)) }
            }
            for (i, x) in parts.enumerated() {
                k.append(x.usd / x.pct)
                if i == 0 { starts.append(.min); continue }
                let gap = usable.filter { $0 >= parts[i - 1].last && $0 <= x.first }, density = gap.map { log(account[$0]! / pct[$0]!) }
                starts.append(gap[(1..<gap.count).max { abs(density[$0] - density[$0 - 1]) < abs(density[$1] - density[$1 - 1]) }!])
            }
        }
        private func part(_ d: Int) -> Int { starts.lastIndex { $0 <= d } ?? 0 }
        /// What the whole account used that day. The service caps a day at 100%; such days are filled in from the tokens per percent of the three days around them, but
        /// never below 100%. If that gives less than half, the 100% was not real (the first day of the retention period looks like that) and is ignored.
        func dollars(_ d: Int) -> (usd: Double, capped: Bool)? {
            guard !k.isEmpty, let p = pct[d], let tok = account[d] else { return nil }
            if p < 99.5 { return (p * k[part(d)], false) }
            let near = usable.filter { abs($0 - d) <= 3 && part($0) == part(d) }.map { account[$0]! / pct[$0]! }.sorted()
            guard !near.isEmpty, case let real = tok / near[near.count / 2], real > 50 else { return nil }
            return (max(100, real) * k[part(d)], true)
        }
    }
}
