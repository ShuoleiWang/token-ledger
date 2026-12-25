import XCTest
@testable import LedgerCore

final class CodexTests: XCTestCase {
    var dir: URL!, logs: URL!, store: Store!
    let t0 = JSONLScanner.parseDate("2026-12-20T00:00:00Z")!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cx-\(UUID().uuidString)"); logs = dir.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        store = try Store(url: dir.appendingPathComponent("t.sqlite")); try JSONLScanner.setExtraRoots([logs.path], store)
    }
    override func tearDown() { store = nil; try? FileManager.default.removeItem(at: dir) }

    private func iso(_ s: Double) -> String { Date(timeIntervalSince1970: Double(t0) / 1000 + s).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) }
    private func meta(_ at: Double, fork: Bool = false) -> String { #"{"timestamp":"\#(iso(at))","type":"session_meta","payload":{"id":"x","timestamp":"\#(iso(at))"\#(fork ? #","forked_from_id":"p""# : "")}}"# }
    private func turn(_ at: Double, _ m: String = "gpt-6.3-astra") -> String { #"{"timestamp":"\#(iso(at))","type":"turn_context","payload":{"model":"\#(m)"}}"# }
    private func count(_ at: Double, total: Int, last: Int, cached: Int = 0, out: Int = 0) -> String {
        #"{"timestamp":"\#(iso(at))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":0},"last_token_usage":{"input_tokens":\#(last),"cached_input_tokens":\#(cached),"cache_write_input_tokens":0,"output_tokens":\#(out)}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":36.0,"window_minutes":10080,"resets_at":1999999999},"credits":{"has_credits":true,"balance":"120.5"}}}}"#
    }
    private func write(_ n: String, _ l: [String]) throws { try (l.joined(separator: "\n") + "\n").write(to: logs.appendingPathComponent("rollout-\(n).jsonl"), atomically: false, encoding: .utf8) }
    private func scan() throws -> (n: Int, tok: Int) { try CodexScanner.scan(into: store, home: false); var r = (0, 0); try store.run("SELECT COUNT(*),SUM(inp+out) FROM cx_usage") { r = ($0.int(0), $0.int(1)) }; return r }

    func testPricing() {
        // GPT-6.3 Astra: 100k input of which 80k cached, 10k output = 0.16 + 0.032 + 0.40
        XCTAssertEqual(CodexPricing.cost(model: "gpt-6.3-astra", input: 100_000, cached: 80_000, cacheWrite: 0, output: 10_000, tier: nil)!, 0.592, accuracy: 1e-9)
        // Above 272k the whole request costs the long-context rate: 16 in, 60 out
        XCTAssertEqual(CodexPricing.cost(model: "gpt-6.3-astra", input: 272_001, cached: 0, cacheWrite: 0, output: 1_000, tier: "default")!, 272_001 * 16e-6 + 0.06, accuracy: 1e-9)
        XCTAssertEqual(CodexPricing.cost(model: "gpt-6.3-astra", input: 272_000, cached: 0, cacheWrite: 0, output: 0, tier: nil)!, 2.176, accuracy: 1e-9)
        XCTAssertEqual(CodexPricing.cost(model: "gpt-5.5", input: 100_000, cached: 0, cacheWrite: 0, output: 0, tier: "priority")!, 1.25, accuracy: 1e-9)
        XCTAssertNil(CodexPricing.cost(model: "codex-auto-review", input: 1, cached: 0, cacheWrite: 0, output: 1, tier: nil))
    }

    func testForkedHistoryIsCountedOnceAndKeepsItsRealTime() throws {
        try write("parent", [meta(0), turn(1), count(100, total: 10, last: 10), count(200, total: 30, last: 20), count(200, total: 30, last: 20)])
        // Forked a day later: two old entries rewritten with the time of the fork, a third that only exists here, and one really new request
        try write("fork", [meta(86_400, fork: true), turn(86_400.1), count(86_400.1, total: 10, last: 10), count(86_400.1, total: 30, last: 20), count(86_400.1, total: 70, last: 40), count(86_500, total: 150, last: 80)])
        let r = try scan()
        XCTAssertEqual(r.n, 4); XCTAssertEqual(r.tok, 150)
        var day0 = 0; try store.run("SELECT SUM(inp) FROM cx_usage WHERE ts<?", [t0 + 86_400_000]) { day0 = $0.int(0) }
        XCTAssertEqual(day0, 30)
    }

    func testAppendAndCompressedCopy() throws {
        try write("a", [meta(0), turn(1), count(100, total: 10, last: 10)])
        XCTAssertEqual(try scan().n, 1)
        let f = logs.appendingPathComponent("rollout-a.jsonl")
        let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: Data((count(200, total: 30, last: 20) + "\n").utf8)); try h.close()
        XCTAssertEqual(try scan().n, 2)
        // Codex later compresses the log to .zst. Same content, must not count twice; the appended request keeps the earlier model
        let z = Process(); z.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/zstd"); z.arguments = ["-q", "--rm", f.path]
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: z.executableURL!.path)); try z.run(); z.waitUntilExit()
        XCTAssertEqual(try scan().n, 2)
        var unpriced = -1; try store.run("SELECT COUNT(*) FROM cx_usage WHERE cost IS NULL") { unpriced = $0.int(0) }
        XCTAssertEqual(unpriced, 0)
        try store.exec("DELETE FROM cx_usage; DELETE FROM cx_files"); let r = try scan(); XCTAssertEqual(r.n, 2); XCTAssertEqual(r.tok, 30)
    }

    func testOtherDevicesAreTheAccountGap() throws {
        try write("a", [meta(0), turn(1), count(100, total: 60_000_000, last: 60_000_000)])
        _ = try scan()
        try CodexAccount.days(["dailyUsageBuckets": [["startDate": "2026-12-20", "tokens": 100_000_000], ["startDate": "2026-12-19", "tokens": 60_000_000]]], store)
        try store.run("UPDATE cx_usage SET base=60")       // $1 per million
        let s = try Report.build(store, now: t0 + 10 * 86_400_000)
        XCTAssertEqual(s.total(from: 0, source: .codexOther), 100, accuracy: 1e-6)
        XCTAssertEqual(s.estimated(from: 0, source: .codexOther), 100, accuracy: 1e-6)
        XCTAssertEqual(s.total(from: t0, to: t0 + 86_400_000, source: .codexOther), 40, accuracy: 1e-6)
        XCTAssertEqual(s.codex.week, 36); XCTAssertEqual(s.codex.credits, 120.5)
        XCTAssertEqual(Source.allCases.filter { $0.provider == .claude }.reduce(0) { $0 + s.total(from: 0, source: $1) }, 0)
    }

    // MARK: Official daily percentage

    private let astra = "gpt-6.3-astra", luna = "gpt-6-luna"
    private func use(_ day: Int, _ mtok: Int, usd: Double, _ model: String = "gpt-6.3-astra") throws {
        try store.run("INSERT INTO cx_usage VALUES(?,?,0,?,NULL,?,0,0,0,?,?)", ["\(day)\(model)", t0 + day * 86_400_000 + 1000, model, mtok * 1_000_000, usd, usd])
    }
    private func name(_ day: Int) -> String { String(iso(Double(day) * 86_400).prefix(10)) }
    private func official(_ days: [Int: (mtok: Int, pct: [String: Double])]) throws {
        try CodexAccount.days(["dailyUsageBuckets": days.map { ["startDate": name($0.key), "tokens": $0.value.mtok * 1_000_000] }], store)
        XCTAssertTrue(try CodexAccount.share(["units": "percent", "data": days.map { d in ["date": name(d.key), "models": d.value.pct.map { ["model": $0.key, "speed": "standard", "credits": $0.value] }] }], store))
    }
    private func other(_ s: Snapshot, _ day: Int) -> (all: Double, guess: Double) {
        let a = t0 + day * 86_400_000, b = a + 86_400_000, p = s.points.filter { $0.source == .codexOther && $0.ts >= a && $0.ts < b }
        return (p.reduce(0) { $0 + $1.cost }, p.filter { !$0.exact }.reduce(0) { $0 + $1.cost })
    }

    func testOfficialShareIsCalibratedOnLocalOnlyDays() throws {
        try use(0, 50, usd: 100); try use(2, 40, usd: 40); try use(22, 80, usd: 100)
        try official([
            0: (50, [astra: 5]),                       // this Mac only: 1% = $20
            1: (100, [astra: 8, luna: 2]),             // all elsewhere: $200
            2: (100, [astra: 10]),                     // $200 minus $40 on this Mac
            3: (1200, [astra: 100]),                   // capped; the days around it have 10M tokens per 1%, so this was 120%
            20: (400, [astra: 10]), 22: (80, [astra: 2]),   // the basis changed: 1% = $50 from day 20 on
        ])
        try CodexAccount.days(["dailyUsageBuckets": [["startDate": name(-30), "tokens": 100_000_000]]], store)
        let s = try Report.build(store, now: t0 + 40 * 86_400_000)
        XCTAssertEqual(other(s, 0).all, 0)
        XCTAssertEqual(other(s, 1).all, 200, accuracy: 1e-6); XCTAssertEqual(other(s, 1).guess, 0)
        XCTAssertEqual(s.points.filter { $0.source == .codexOther && $0.model == luna }.reduce(0) { $0 + $1.cost }, 40, accuracy: 1e-6)
        XCTAssertEqual(other(s, 2).all, 160, accuracy: 1e-6)
        XCTAssertEqual(other(s, 3).all, 2400, accuracy: 1e-6); XCTAssertEqual(other(s, 3).guess, 2400, accuracy: 1e-6)
        XCTAssertEqual(other(s, 20).all, 500, accuracy: 1e-6)
        // Old days without official detail: local average price x the ratio of both methods where they overlap
        let near = 140 / 90.0, late = 100 / 80.0, ratio = (200 + 160 + 500) / (100 * near + 60 * near + 400 * late)
        XCTAssertEqual(other(s, -30).all, 100 * 240 / 170 * ratio, accuracy: 1e-6); XCTAssertEqual(other(s, -30).guess, other(s, -30).all)
    }

    func testBogusCapAndUnknownUnits() throws {
        // The first day of the retention period reports 100% with tokens for 1%, which cannot be true
        try use(1, 50, usd: 100); try official([0: (10, [astra: 100]), 1: (50, [astra: 5])])
        let s = try Report.build(store, now: t0 + 9 * 86_400_000)
        XCTAssertEqual(other(s, 0).all, 20, accuracy: 1e-6); XCTAssertEqual(other(s, 0).guess, 20, accuracy: 1e-6)
        // Refuse other units; an expired, empty day must not erase what is stored
        XCTAssertFalse(try CodexAccount.share(["units": "credits", "data": [["date": name(1), "models": [["model": astra, "credits": 9]]]]], store))
        XCTAssertTrue(try CodexAccount.share(["units": "percent", "data": [["date": name(1), "models": []]]], store))
        var p = 0.0; try store.run("SELECT SUM(pct) FROM cx_share") { p = $0.double(0) }; XCTAssertEqual(p, 105)
    }

    func testServerSideModelSwapIsRepriced() throws {
        try use(0, 1, usd: 10, "gpt-6-astra"); try use(1, 1, usd: 10, "gpt-6-astra"); try use(1, 1, usd: 2, "gpt-6-sol")
        try official([0: (1, ["gpt-6-astra": 1, "gpt-6.2-astra": 1]), 1: (2, ["gpt-6.2-astra": 3])])
        try CodexAccount.relabel(store, now: t0 + 9 * 86_400_000)
        var r: [String] = []; try store.run("SELECT id,model,base FROM cx_usage ORDER BY id") { r.append("\($0.string(0)) \($0.string(1)) \($0.double(2))") }
        XCTAssertEqual(r, ["0gpt-6-astra gpt-6-astra 10.0", "1gpt-6-astra gpt-6.2-astra 8.0", "1gpt-6-sol gpt-6-sol 2.0"])
    }
}
