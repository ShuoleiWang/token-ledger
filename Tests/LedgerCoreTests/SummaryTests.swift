import XCTest
@testable import LedgerCore

final class SummaryTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; c.firstWeekday = 2; return c }
    private func date(_ s: String) -> Date { Date(timeIntervalSince1970: Double(JSONLScanner.parseDate(s)!) / 1000) }
    private func point(_ s: String, _ src: Source, _ cost: Double, _ model: String = "gpt-6.3-astra", exact: Bool = true) -> Point { Point(ts: JSONLScanner.parseDate(s)!, source: src, model: model, cost: cost, tokens: 10, exact: exact) }
    // Thursday 2026-12-24, noon in New York
    private lazy var now = date("2026-12-24T12:00:00-05:00")
    private var snapshot: Snapshot {
        var s = Snapshot()
        s.points = [
            point("2026-12-24T00:30:00-05:00", .code, 4, "claude-opus-5-6"), point("2026-12-24T11:59:00-05:00", .codex, 6), point("2026-12-23T23:59:00-05:00", .codex, 1),
            point("2026-12-23T09:00:00-05:00", .codexOther, 5, "", exact: false), point("2026-12-12T09:00:00-05:00", .codex, 8), point("2026-10-02T09:00:00-04:00", .antigravity, 2, "gemini-4-neon"),
        ]
        return s
    }

    func testTodayUsesLocalMidnight() {
        let s = Summary(snapshot, provider: nil, period: .today, now: now, calendar: cal)
        XCTAssertEqual(s.total, 10); XCTAssertEqual(s.tokens, 20)
        XCTAssertEqual(s.bars.count, 24); XCTAssertEqual(s.bars[0].parts, [.code: 4]); XCTAssertEqual(s.bars[11].parts, [.codex: 6])
        XCTAssertEqual(s.models.map(\.name), ["GPT-6.3 Astra", "Opus 5.6"])
    }

    func testWeekProviderAndEstimateFilters() {
        let s = Summary(snapshot, provider: .codex, period: .week, now: now, calendar: cal)
        XCTAssertEqual(s.total, 12); XCTAssertEqual(s.estimated, 5); XCTAssertEqual(s.bars.count, 7); XCTAssertEqual(s.bars[5].total, 6)
        XCTAssertEqual(s.days, 6.5, accuracy: 1e-9); XCTAssertEqual(s.models.last?.name, "")
        XCTAssertEqual(Summary(snapshot, provider: .codex, period: .week, estimates: false, now: now, calendar: cal).total, 7)
    }

    func testAllTimeStartsAtTheFirstRecord() {
        let s = Summary(snapshot, provider: nil, period: .all, now: now, calendar: cal)
        XCTAssertEqual(s.total, 26); XCTAssertEqual(s.bars.map(\.total), [2, 0, 24]); XCTAssertEqual(s.cost(.codex), 20)
        XCTAssertEqual(Summary(Snapshot(), provider: nil, period: .all, now: now, calendar: cal).bars.count, 1)
    }

    func testDaylightSavingDaysKeepTheirHours() {
        var s = Snapshot(); s.points = [point("2026-11-01T01:30:00-05:00", .codex, 1), point("2026-11-01T23:30:00-05:00", .codex, 2)]
        let r = Summary(s, provider: nil, period: .today, now: date("2026-11-01T23:45:00-05:00"), calendar: cal)
        XCTAssertEqual(r.bars.count, 25); XCTAssertEqual(r.bars[2].total, 1); XCTAssertEqual(r.bars[24].total, 2)
    }

    func testCSV() {
        var s = Snapshot(); s.points = [point("2026-12-24T11:00:00-05:00", .codex, 1.5), point("2026-12-24T12:00:00-05:00", .codex, 1), point("2026-12-24T23:30:00-05:00", .codexOther, 2, "", exact: false)]
        XCTAssertEqual(Report.csv(s, calendar: cal), "date,provider,source,model,cost_usd,tokens,estimated\n2026-12-24,Codex,Codex,gpt-6.3-astra,2.500000,20,no\n2026-12-24,Codex,Other devices,unknown,2.000000,10,yes\n")
    }
}
