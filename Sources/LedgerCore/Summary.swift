import Foundation

public enum Period: String, CaseIterable, Sendable { case today, week, month, all }

/// Everything the panel shows for one provider (or all) and one period, computed in a single pass.
public struct Summary: Sendable {
    public struct Slice: Sendable { public var cost = 0.0, estimated = 0.0, first = Int.max }
    public struct Bar: Sendable, Identifiable { public var date: Date; public var parts: [Source: Double] = [:]; public var id: Date { date }; public var total: Double { parts.values.reduce(0, +) } }

    public private(set) var total = 0.0, estimated = 0.0, tokens = 0
    public private(set) var sources: [Source: Slice] = [:]
    /// Most expensive first. The name is empty where the model is not known.
    public private(set) var models: [(name: String, cost: Double)] = []
    /// One bar per hour, day or month, including empty ones
    public private(set) var bars: [Bar] = []
    public private(set) var unit = Calendar.Component.day
    /// Days the total covers, for the daily average
    public private(set) var days = 1.0
    public private(set) var start = Date.distantPast

    public init() {}
    public init(_ s: Snapshot, provider: Provider?, period: Period, estimates: Bool = true, now: Date = Date(), calendar c: Calendar = .current) {
        let points = s.points.filter { (provider == nil || $0.source.provider == provider) && (estimates || $0.exact) && $0.cost > 0 }
        let today = c.startOfDay(for: now), first = points.map(\.ts).min()
        func ms(_ d: Date) -> Int { Int(d.timeIntervalSince1970 * 1000) }
        func back(_ n: Int) -> Date { c.date(byAdding: .day, value: -n, to: today)! }

        switch period {
        case .today: start = today; unit = .hour
        case .week: start = back(6)
        case .month: start = back(29)
        case .all: start = first.map { c.dateInterval(of: .month, for: Date(timeIntervalSince1970: Double($0) / 1000))!.start } ?? today; unit = .month
        }
        if period == .all { days = max(1, now.timeIntervalSince(first.map { c.startOfDay(for: Date(timeIntervalSince1970: Double($0) / 1000)) } ?? today) / 86_400) }
        else if period != .today { days = max(1, now.timeIntervalSince(start) / 86_400) }

        // Calendar math per point would be slow with tens of thousands of points, so look them up in sorted borders
        func borders(_ from: Date, _ to: Date, _ u: Calendar.Component) -> [Date] { var a = [from]; while let n = c.date(byAdding: u, value: 1, to: a.last!), n < to { a.append(n) }; return a }
        func slot(_ b: [Int], _ t: Int) -> Int { var l = 0, h = b.count; while l < h { let m = (l + h) / 2; if b[m] <= t { l = m + 1 } else { h = m } }; return l - 1 }
        let end = c.date(byAdding: .day, value: 1, to: today)!
        bars = borders(start, end, unit).map { Bar(date: $0) }
        let barAt = bars.map { ms($0.date) }, from = ms(start)

        var names: [String: Double] = [:]
        for p in points {
            guard p.ts >= from else { continue }
            total += p.cost; tokens += p.tokens; if !p.exact { estimated += p.cost }
            var x = sources[p.source] ?? Slice(); x.cost += p.cost; if !p.exact { x.estimated += p.cost }; x.first = min(x.first, p.ts); sources[p.source] = x
            names[p.model.isEmpty ? "" : Pricing.displayName(p.model), default: 0] += p.cost
            bars[slot(barAt, p.ts)].parts[p.source, default: 0] += p.cost
        }
        models = names.map { ($0.key, $0.value) }.sorted { $0.cost > $1.cost }
    }

    public func cost(_ p: Provider) -> Double { sources.reduce(0) { $1.key.provider == p ? $0 + $1.value.cost : $0 } }
}

extension Report {
    /// One line per local day, source and model, for spreadsheets.
    public static func csv(_ s: Snapshot, calendar c: Calendar = .current) -> String {
        struct Key: Hashable { var day: DateComponents; var source: Source; var model: String; var exact: Bool }
        var rows: [Key: (cost: Double, tokens: Int)] = [:]
        for p in s.points where p.cost > 0 {
            let k = Key(day: c.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(p.ts) / 1000)), source: p.source, model: p.model, exact: p.exact), o = rows[k] ?? (0, 0)
            rows[k] = (o.cost + p.cost, o.tokens + p.tokens)
        }
        func field(_ v: String) -> String { v.contains(where: { ",\"\n".contains($0) }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v }
        let lines = rows.map { k, v in
            (String(format: "%04d-%02d-%02d", k.day.year!, k.day.month!, k.day.day!), k.source.provider.rawValue, k.source.title, k.model.isEmpty ? "unknown" : k.model, String(format: "%.6f", v.cost), "\(v.tokens)", k.exact ? "no" : "yes")
        }.sorted { ($0.0, $0.1, $0.2, $0.3, $0.6) < ($1.0, $1.1, $1.2, $1.3, $1.6) }
        return (["date,provider,source,model,cost_usd,tokens,estimated"] + lines.map { [$0.0, $0.1, $0.2, $0.3, $0.4, $0.5, $0.6].map(field).joined(separator: ",") }).joined(separator: "\n") + "\n"
    }
}
