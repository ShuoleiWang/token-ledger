import Foundation
import LedgerCore

/// Made-up usage for screenshots and for trying the app without any logs. Always the same numbers for the same day.
enum Demo {
    /// Late afternoon, so that today has something to show at any hour
    static var now: Date { Calendar.current.startOfDay(for: Date()).addingTimeInterval(17.4 * 3600) }
    static func snapshot(now: Date) -> Snapshot {
        var s = Snapshot(), seed: UInt64 = 0x5eed_1ed6
        func random() -> Double { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(seed >> 33) / Double(1 << 31) }
        let c = Calendar.current, today = c.startOfDay(for: now)
        // source, model, share of the day, first day of use (days ago)
        let mix: [(Source, String, Double, Int)] = [
            (.code, "claude-opus-5-6", 0.34, 420), (.code, "claude-sonnet-5-6", 0.10, 420), (.code, "claude-haiku-5-5", 0.02, 300), (.cloud, "claude-opus-5-6", 0.07, 200), (.chat, "claude-fable-5-2", 0.13, 420),
            (.codex, "gpt-6.3-astra", 0.17, 260), (.codexOther, "gpt-6.3-astra", 0.06, 260), (.codex, "gpt-6.1-terra", 0.03, 260), (.antigravity, "gemini-4-carbon", 0.06, 120), (.antigravity, "gemini-4-neon", 0.03, 120),
        ]
        for back in 0...420 {
            let day = c.date(byAdding: .day, value: -back, to: today)!, weekend = c.isDateInWeekend(day), growth = pow(1 - Double(back) / 520, 1.6)
            let size = 74 * growth * (weekend ? 0.30 : 1) * (0.35 + 1.3 * random()) * (random() < 0.06 ? 0.1 : 1)
            for hour in 8..<24 {
                let shape = exp(-pow((Double(hour) - 14.5) / 4.2, 2)) * (0.5 + random()) / 5.6, at = c.date(byAdding: .hour, value: hour, to: day)!.addingTimeInterval(1500 * random())
                guard at <= now else { continue }
                for (source, model, share, from) in mix where back <= from {
                    let cost = size * shape * share * (0.4 + 1.2 * random())
                    s.points.append(Point(ts: Int(at.timeIntervalSince1970 * 1000), source: source, model: model, cost: cost, tokens: Int(cost * 1_400_000), exact: source != .codexOther))
                }
            }
        }
        func ms(_ hours: Double) -> Int { Int((now.timeIntervalSince1970 + hours * 3600) * 1000) }
        (s.five, s.fiveReset, s.week, s.weekReset) = (38, ms(2.4), 61, ms(70))
        (s.codex.five, s.codex.fiveReset, s.codex.week, s.codex.weekReset, s.codex.credits) = (12, ms(3.6), 82, ms(41), 2_450)
        (s.antigravity.five, s.antigravity.fiveReset, s.antigravity.week, s.antigravity.weekReset) = (7, ms(4.2), 24, ms(120))
        return s
    }
    static let chats = [("Migrate the billing service", 48.2), ("Plan a week in Lisbon", 21.7), ("Why is the sky dark at night?", 12.9), ("Quarterly report, second draft", 8.4)].map { ChatRow(id: $0.0, title: $0.0, cost: $0.1, exact: true) }
    static let rates = ExchangeRates(date: "2026-12-24", perEuro: ["USD": 1.17, "GBP": 0.87, "JPY": 182, "CNY": 8.25, "KRW": 1700, "BRL": 6.4, "CHF": 0.93, "INR": 105])
}
