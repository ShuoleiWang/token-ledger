import XCTest
@testable import LedgerCore

final class Tests: XCTestCase {
    var dir: URL!
    var store: Store!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        store = try Store(url: dir.appendingPathComponent("t.sqlite"))
    }
    override func tearDown() { store = nil; try? FileManager.default.removeItem(at: dir) }

    func testPricing() {
        // The example in the docs: Opus 5.6 with 50k input and 15k output = 0.20 + 0.30; with 40k read from the cache the input is 0.04 + 0.008
        XCTAssertEqual(Pricing.cost(model: "claude-opus-5-6", usage: .init(input: 50_000, output: 15_000))!, 0.50, accuracy: 1e-9)
        XCTAssertEqual(Pricing.cost(model: "claude-opus-5-6", usage: .init(input: 10_000, output: 15_000, cacheRead: 40_000))!, 0.348, accuracy: 1e-9)
        // Haiku 5.5 switches the whole request to the higher tier above 100k tokens
        XCTAssertEqual(Pricing.cost(model: "claude-haiku-5-5", usage: .init(input: 100_000))!, 0.01, accuracy: 1e-9)
        XCTAssertEqual(Pricing.cost(model: "claude-haiku-5-5", usage: .init(input: 100_001))!, 0.0500005, accuracy: 1e-9)
        XCTAssertEqual(Pricing.cost(model: "claude-fable-5-2", usage: .init(cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, webSearches: 100))!, 27, accuracy: 1e-9)
        XCTAssertEqual(Pricing.cost(model: "claude-opus-5-6", usage: .init(output: 1_000_000), fast: true, usOnly: true)!, 44, accuracy: 1e-9)
        XCTAssertNil(Pricing.cost(model: "claude-nova-9", usage: .init(output: 1)))
        XCTAssertEqual(Pricing.normalize("claude-opus-4-5-20251101[1m]"), "claude-opus-4-5")
    }

    func testDate() {
        XCTAssertEqual(JSONLScanner.parseDate("2026-12-24T11:31:24.123Z"), 1_798_111_884_123)
        XCTAssertEqual(JSONLScanner.parseDate("2026-12-24T19:31:24.123456+08:00"), 1_798_111_884_123)
        XCTAssertNil(JSONLScanner.parseDate("yesterday at noon"))
    }

    private func line(_ id: String, out: Int, ts: String = "2026-12-24T00:00:00.000Z") -> String {
        #"{"type":"assistant","timestamp":"\#(ts)","requestId":"r","cwd":"/x","message":{"id":"\#(id)","model":"claude-opus-5-6","content":[{"type":"text","text":"padding padding padding padding"}],"usage":{"input_tokens":1,"output_tokens":\#(out),"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
    }

    func testScannerDedupesAndResumes() throws {
        let root = dir.appendingPathComponent("logs"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONLScanner.setExtraRoots([root.path], store)
        let f = root.appendingPathComponent("a.jsonl"), g = root.appendingPathComponent("fork.jsonl")
        func rows() throws -> [String: Int] { var r: [String: Int] = [:]; try store.run("SELECT id,out FROM usage WHERE source='device'") { r[$0.string(0)] = $0.int(1) }; return r }
        // Two lines of one message: the larger output wins. The last line is still being written
        let tail = line("t3", out: 7)
        try (line("t1", out: 5) + "\n" + line("t1", out: 90) + "\n" + String(tail.prefix(300))).write(to: f, atomically: false, encoding: .utf8)
        try JSONLScanner.scan(into: store, home: false)
        XCTAssertEqual(try rows(), ["t1": 90])
        // Finish that line; a forked file repeats the old message
        let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: Data((tail.dropFirst(300) + "\n").utf8)); try h.close()
        try (line("t1", out: 90) + "\n" + line("t4", out: 1) + "\n").write(to: g, atomically: false, encoding: .utf8)
        try JSONLScanner.scan(into: store, home: false)
        XCTAssertEqual(try rows(), ["t1": 90, "t3": 7, "t4": 1])
    }

    func testSnappyAndV8() throws {
        // {a:"hi", b:[1,-2], c:"你", d: a reference to b}
        var v: [UInt8] = [0xff, 0x0f, 0x6f]
        v += [0x22, 1, 0x61, 0x22, 2, 0x68, 0x69]
        v += [0x22, 1, 0x62, 0x41, 2, 0x49, 2, 0x49, 3, 0x24, 0, 2]
        v += [0x22, 1, 0x63, 0x63, 2, 0x60, 0x4f]
        v += [0x22, 1, 0x64, 0x5e, 1, 0x7b, 4]
        func check(_ d: Data) throws {
            let o = try XCTUnwrap(try V8Value.decode(d) as? [String: Any])
            XCTAssertEqual(o["a"] as? String, "hi"); XCTAssertEqual(o["b"] as? [Int], [1, -2]); XCTAssertEqual(o["c"] as? String, "你"); XCTAssertEqual(o["d"] as? [Int], [1, -2])
        }
        try check(Data(v))
        try check(Data([0xff, 0x11, 0x02, UInt8(v.count), UInt8((v.count - 1) << 2)] + v))
        // Overlapping copy: one literal a, then 7 bytes from offset 1
        XCTAssertEqual(try V8Value.unsnappy([8, 0, 0x61, UInt8(3 << 2 | 1), 1], from: 0), Array(repeating: 0x61, count: 8))
        XCTAssertThrowsError(try V8Value.decode(Data(v.dropLast(6))))
        XCTAssertThrowsError(try V8Value.unsnappy([8, 0, 0x61, UInt8(3 << 2 | 1), 9], from: 0))
    }

    private func result(_ ts: String, _ cum: Double, _ since: Double?) -> [String: Any] {
        var e: [String: Any] = ["type": "result", "created_at": ts, "modelUsage": ["claude-opus-5-6": ["costUSD": cum, "outputTokens": 10]]]
        if let since { e["model_usage_since_last_result"] = ["claude-opus-5-6": ["costUSD": since]] }
        return e
    }

    func testCloudTotalSurvivesPartialThenFullHistory() throws {
        let tail = [result("2026-12-23T10:00:00Z", 100, 10), result("2026-12-23T11:00:00Z", 105, 5)]
        try CloudIngest.cloudEvents(session: "code:cse_X", events: tail, fetched: 1, store: store)
        XCTAssertEqual(try Report.sessionPoints(store).points.reduce(0) { $0 + $1.cost }, 105, accuracy: 1e-6)
        // The full history arrives later; the total must not change
        try CloudIngest.cloudEvents(session: "session_X", events: [result("2026-12-22T09:00:00Z", 90, 90)] + tail, fetched: 2, store: store)
        XCTAssertEqual(try Report.sessionPoints(store).points.reduce(0) { $0 + $1.cost }, 105, accuracy: 1e-6)
        // The running total starts over when the worker restarts
        try CloudIngest.cloudEvents(session: "session_X", events: [result("2026-12-24T09:00:00Z", 3, 3)], fetched: 3, store: store)
        XCTAssertEqual(try Report.sessionPoints(store).points.reduce(0) { $0 + $1.cost }, 108, accuracy: 1e-6)
    }

    func testRemoteControlSessionOnThisMacIsNotCountedTwice() throws {
        try store.upsertUsage(id: "m1", ts: 1, source: "code", model: "claude-opus-5-6", group: "", usage: .init(output: 1), fast: false, usOnly: false)
        try CloudIngest.cloudEvents(session: "cse_B", events: [["type": "assistant", "message": ["id": "m1"]], result("2026-12-23T10:00:00Z", 9, 9)], fetched: 1, store: store)
        XCTAssertTrue(try Report.sessionPoints(store).points.isEmpty)
    }

    func testExchangeRates() throws {
        let r = try XCTUnwrap(ExchangeRates.parse("<Cube time='2026-12-24'><Cube currency='USD' rate='1.2500'/><Cube currency='JPY' rate='200.0'/></Cube>"))
        XCTAssertEqual(r.date, "2026-12-24"); XCTAssertEqual(r.currencies, ["EUR", "JPY", "USD"])
        XCTAssertEqual(r.perDollar("USD"), 1); XCTAssertEqual(r.perDollar("EUR"), 0.8); XCTAssertEqual(r.perDollar("JPY"), 160); XCTAssertNil(r.perDollar("XYZ"))
        XCTAssertNil(ExchangeRates.parse("<html>maintenance</html>")); XCTAssertNil(ExchangeRates.stored(store))
    }

    // MARK: Limits

    private let t0 = 1_798_000_000_000, hour = 3_600_000
    private func spend(_ h: Int, _ model: String, _ dollars: Double) throws {
        try store.upsertUsage(id: "\(h)\(model)", ts: t0 + h * hour - 1, source: "code", model: model, group: "", usage: .init(output: 1), fast: false, usOnly: false, cost: dollars)
    }
    private func quota(_ h: Int, week: Double, code: Double? = nil, chat: Double? = nil) throws {
        try store.run("INSERT INTO quota(ts,week,week_start,share_code,share_chat,share_cowork,share_other) VALUES(?,?,?,?,?,0,0)", [t0 + h * hour, week, code == nil ? nil : t0, code, chat])
    }
    /// This Mac spends $10 per 1% on Fable and $30 per 1% on Opus, which is enough to learn the rate
    private func history() throws -> Double {
        var w = 0.0; try quota(0, week: 0, code: 0, chat: 0)
        for i in 1...8 { let f = Double(i % 3 + 1) * 20, o = Double(i % 4 + 1) * 45; try spend(i, "claude-fable-5-2", f); try spend(i, "claude-opus-5-6", o); w += f / 10 + o / 30; try quota(i, week: w, code: w, chat: 0) }
        return w
    }

    func testRateIsLearnedPerModel() throws {
        _ = try history()
        let r = try XCTUnwrap(try Report.build(store).rate)
        XCTAssertEqual(r.fable, 10, accuracy: 0.01); XCTAssertEqual(r.other, 30, accuracy: 0.01)
    }

    func testChatFollowsServerShare() throws {
        let w = try history()
        try quota(10, week: w + 4, code: w, chat: 4)
        let s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 120, accuracy: 0.5)
        XCTAssertEqual(s.total(from: 0, source: .other), 0)
    }

    func testOtherComputerShowsUpAsGap() throws {
        let w = try history()
        try quota(10, week: w + 20, code: w + 20, chat: 0)
        let s = try Report.build(store)
        XCTAssertGreaterThan(s.total(from: 0, source: .other), 20 * 10); XCTAssertLessThan(s.total(from: 0, source: .other), 20 * 30)
        XCTAssertEqual(s.total(from: 0, source: .chat), 0)
    }

    func testUsageResponse() throws {
        let j = #"{"five_hour":{"utilization":6,"utilization_precise":5.4,"resets_at":"2026-12-17T16:10:00+00:00"},"seven_day":{"utilization":58,"utilization_precise":57.7,"resets_at":"2026-12-17T20:00:00+00:00"},"limits":[{},{},{"percent_precise":100,"scope":{"model":{"display_name":"Fable"}}}],"weekly_scoped_shares":[{"limit_index":2,"allowance_percent_of_weekly":50}],"seven_day_breakdown":{"window_started_at":"2026-12-10T20:00:00+00:00","rows":[{"key":"claude_code","percent":90},{"key":"chat","percent":10}]}}"#
        XCTAssertTrue(try CloudIngest.quota(JSONSerialization.jsonObject(with: Data(j.utf8)) as! [String: Any], at: 5, origin: "t", store: store))
        let q = try XCTUnwrap(try Report.quotaSamples(store).first)
        XCTAssertEqual(q.week, 57.7); XCTAssertEqual(q.code!, 51.93, accuracy: 1e-9); XCTAssertEqual(q.chat!, 5.77, accuracy: 1e-9); XCTAssertEqual(q.fable, 50)
    }

    func testChatEstimatorCountsEachToolRoundAsACall() {
        func m(_ id: String, _ p: String, _ who: String, _ c: [[String: Any]]) -> [String: Any] { ["uuid": id, "parent_message_uuid": p, "sender": who, "created_at": "2026-12-23T10:00:00Z", "content": c] }
        let tool: [[String: Any]] = [["type": "tool_use", "name": "Bash", "input": ["command": "ls"]], ["type": "tool_result", "name": "Bash", "content": [["type": "text", "text": String(repeating: "a", count: 1000)]]]]
        let t = ChatEstimator.turns(messages: [m("h", "root", "human", [["type": "text", "text": "hello"]]), m("a", "h", "assistant", tool + tool + [["type": "text", "text": "done"]])], model: "claude-opus-5-6", hub: true)
        XCTAssertEqual(t.count, 1); XCTAssertEqual(t[0].calls, 3)
        let base = Int(ChatEstimator.basePrompt(true))
        XCTAssertGreaterThan(t[0].usage.cacheRead, 2 * base)            // calls 2 and 3 each read the prefix
        XCTAssertLessThan(t[0].usage.cacheWrite1h, base + 3_000)        // the prefix is written once
    }

    // MARK: Chats use the official cost

    private func addChat(session: String?) throws {
        var c: [String: Any] = ["uuid": "c1", "name": "x", "model": "claude-opus-5-6", "created_at": "2026-12-22T00:00:00Z", "updated_at": "2026-12-23T12:00:00Z"]
        if let session { c["workspace_session_id"] = session }
        try CloudIngest.chatList([c], store: store)
        // Transcript estimate: 1 part on the 22nd, 3 parts on the 23rd
        for (id, ts, cost) in [("a", "2026-12-22T10:00:00Z", 1.0), ("b", "2026-12-23T09:00:00Z", 3.0)] {
            try store.run("INSERT INTO chat_turns VALUES(?,'c1',?,'claude-opus-5-6',1,0,0,0,0,0,?)", [id, JSONLScanner.parseDate(ts), cost])
        }
    }
    private func usage(_ cost: Double) -> [String: Any] { ["usage": ["cost_usd": cost, "input_tokens": 10]] }
    private let day23 = JSONLScanner.parseDate("2026-12-23T00:00:00Z")!

    func testChatUsesOfficialCostSpreadByTranscript() throws {
        try addChat(session: "cse_H")
        try CloudIngest.sessionUsage(session: "cse_H", metadata: usage(40), at: 1, store: store)
        let s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 40, accuracy: 1e-6)
        XCTAssertEqual(s.total(from: day23, source: .chat), 30, accuracy: 1e-6)
        XCTAssertEqual(s.estimated(from: 0, source: .chat), 0)
        XCTAssertEqual(s.total(from: 0, source: .cloud), 0)
    }

    func testMetadataThatRestartedIsOnlyALowerBound() throws {
        try addChat(session: "cse_H")
        try CloudIngest.cloudEvents(session: "cse_H", events: [result("2026-12-23T10:00:00Z", 100, 10)], fetched: 1, chat: true, store: store)
        try CloudIngest.sessionUsage(session: "cse_H", metadata: usage(30), at: 1, store: store)
        XCTAssertEqual(try Report.build(store).total(from: 0, source: .chat), 100, accuracy: 1e-6)
        // Whatever exceeds the result total is the last round, still open
        try CloudIngest.sessionUsage(session: "cse_H", metadata: usage(104), at: 2, store: store)
        XCTAssertEqual(try Report.build(store).total(from: 0, source: .chat), 104, accuracy: 1e-6)
    }

    // MARK: Rounds that are still running

    /// One model call. On Opus 5.6, 50,000 output tokens cost one dollar
    private func call(_ id: String, _ ts: String, _ dollars: Double, _ model: String = "claude-opus-5-6", text: String = "") -> [String: Any] {
        ["type": "assistant", "created_at": ts, "message": ["id": id, "model": model, "usage": ["input_tokens": 1, "output_tokens": Int(dollars * 50_000)], "content": [["type": "text", "text": text]]]]
    }
    private func at(_ s: String) -> Int { JSONLScanner.parseDate(s)! }
    private func look(_ now: String, _ cost: Double?, running: Bool, from: String? = nil, _ events: [[String: Any]]) throws {
        try CloudIngest.cloudEvents(session: "cse_H", events: events, fetched: 1, chat: true, store: store)
        try CloudIngest.session("cse_H", metadata: cost.map(usage), running: running, events: events, oldest: from.map(at) ?? 0, at: at(now), store: store)
    }
    private func chat(from: Int = 0, to: Int = .max) throws -> Double { try Report.build(store).total(from: from, to: to, source: .chat) }
    private func start(_ ts: String) -> [String: Any] { ["type": "system", "subtype": "init", "created_at": ts] }

    func testRunningRoundIsAddedUpUntilTheOfficialTotalMoves() throws {
        try addChat(session: "cse_H")
        // The total is from before the round; the call before its start is already part of it
        try look("2026-12-23T11:00:00Z", 40, running: true, [call("m3", "2026-12-23T10:50:00Z", 3), call("m2", "2026-12-23T10:10:00Z", 2), start("2026-12-23T10:00:00Z"), call("m1", "2026-12-23T09:00:00Z", 5)])
        var s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 45, accuracy: 0.01); XCTAssertEqual(s.estimated(from: 0, source: .chat), 5, accuracy: 0.01)
        // Only new calls come in; nothing counts twice
        try look("2026-12-23T11:10:00Z", 40, running: true, from: "2026-12-23T10:50:00Z", [call("m4", "2026-12-23T11:05:00Z", 1), call("m3", "2026-12-23T10:50:00Z", 3)])
        XCTAssertEqual(try chat(), 46, accuracy: 0.01)
        // The round ends: the official number replaces the estimate
        try look("2026-12-23T12:00:00Z", 46.5, running: false, from: "2026-12-23T11:05:00Z", [])
        s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 46.5, accuracy: 1e-6); XCTAssertEqual(s.estimated(from: 0, source: .chat), 0)
    }

    func testNewWorkerSettlesWhatCameBefore() throws {
        try addChat(session: "cse_H")
        try look("2026-12-22T22:30:00Z", 10, running: true, [call("m1", "2026-12-22T22:20:00Z", 2), start("2026-12-22T22:00:00Z")])
        XCTAssertEqual(try chat(), 12, accuracy: 0.01)
        // Three quarters of the work was done after midnight, by another model
        try look("2026-12-23T02:00:00Z", 22, running: true, from: "2026-12-22T22:20:00Z", [call("m4", "2026-12-23T01:50:00Z", 1), start("2026-12-23T01:30:00Z"), call("m2", "2026-12-23T01:00:00Z", 3, "claude-fable-5-2")])
        let s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 23, accuracy: 0.01); XCTAssertEqual(s.estimated(from: 0, source: .chat), 1, accuracy: 0.01)
        XCTAssertEqual(s.total(from: day23, source: .chat), 12 * 0.75 + 1, accuracy: 0.01)
        XCTAssertEqual(s.points.filter { $0.source == .chat && $0.model == "claude-fable-5-2" }.reduce(0) { $0 + $1.cost }, 9, accuracy: 0.01)
    }

    func testTotalReadBeforeItMovedIsNotMistakenForANewerOne() throws {
        try addChat(session: "cse_H")
        try look("2026-12-23T08:30:00Z", 10, running: true, [call("m1", "2026-12-23T08:10:00Z", 2), start("2026-12-23T08:00:00Z")])
        // A new worker has started, but the total still is the old one
        try look("2026-12-23T09:00:30Z", 10, running: true, from: "2026-12-23T08:10:00Z", [start("2026-12-23T09:00:00Z")])
        XCTAssertEqual(try chat(), 12, accuracy: 0.01)
        try look("2026-12-23T09:10:00Z", 12.1, running: true, from: "2026-12-23T09:00:00Z", [call("m2", "2026-12-23T09:05:00Z", 4)])
        XCTAssertEqual(try chat(), 16.1, accuracy: 0.01)
    }

    func testCallsInPiecesUseTheLargerOfReportedAndCountedOutput() throws {
        try addChat(session: "cse_H")
        // 100,000 letters are 44,000 tokens or 88 cents; the events only report the first 0.0002
        let half = String(repeating: "a", count: 50_000)
        try look("2026-12-23T10:30:00Z", 10, running: true, [call("m1", "2026-12-23T10:20:00Z", 0.0002, text: half), start("2026-12-23T10:00:00Z")])
        try look("2026-12-23T10:40:00Z", 10, running: true, from: "2026-12-23T10:20:00Z", [call("m1", "2026-12-23T10:20:01Z", 0.0002, text: half)])
        XCTAssertEqual(try chat(), 10.88, accuracy: 0.01)
        try look("2026-12-23T10:50:00Z", 10, running: true, from: "2026-12-23T10:20:01Z", [call("m1", "2026-12-23T10:20:02Z", 1.5)])
        XCTAssertEqual(try chat(), 11.5, accuracy: 0.01)
    }

    func testFirstRoundCountsBeforeAnyOfficialTotal() throws {
        try addChat(session: "cse_H")
        try look("2026-12-23T10:30:00Z", nil, running: true, [call("m1", "2026-12-23T10:20:00Z", 2), start("2026-12-23T10:00:00Z")])
        XCTAssertEqual(try chat(), 2, accuracy: 0.01, "calls, not the replayed transcript")
    }

    func testLongChatTurnIsSpreadOverItsHours() throws {
        // One result for the whole round, on the 23rd; the work done on the 22nd has to count for the 22nd
        try addChat(session: "cse_H")
        try CloudIngest.cloudEvents(session: "cse_H", events: [result("2026-12-23T10:00:00Z", 100, 100)], fetched: 1, chat: true, store: store)
        let s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, to: day23, source: .chat), 25, accuracy: 1e-6)
        XCTAssertEqual(s.total(from: day23, source: .chat), 75, accuracy: 1e-6)
    }

    func testOldChatWithoutSessionStaysEstimated() throws {
        try addChat(session: nil)
        let s = try Report.build(store)
        XCTAssertEqual(s.total(from: 0, source: .chat), 4, accuracy: 1e-6); XCTAssertEqual(s.estimated(from: 0, source: .chat), 4, accuracy: 1e-6)
    }
}
