import Network
import SQLite3
import XCTest
@testable import LedgerCore

final class AntigravityTests: XCTestCase {
    private func varint(_ n: Int) -> [UInt8] { var v = UInt64(n), o: [UInt8] = []; repeat { var b = UInt8(v & 127); v >>= 7; if v > 0 { b |= 128 }; o.append(b) } while v > 0; return o }
    private func i(_ f: Int, _ v: Int) -> [UInt8] { varint(f << 3) + varint(v) }
    private func b(_ f: Int, _ v: [UInt8]) -> [UInt8] { varint(f << 3 | 2) + varint(v.count) + v }
    private func s(_ f: Int, _ v: String) -> [UInt8] { b(f, Array(v.utf8)) }
    private func gen(_ id: String, step: Int, input: Int, cached: Int, output: Int) -> [UInt8] {
        b(1, b(4, i(1, 1427) + i(2, input) + i(3, output) + i(5, cached) + s(7, id)) + s(19, "gemini-4-carbon") + b(20, s(1, "model_enum") + s(2, "MODEL_PLACEHOLDER_M427")) + b(20, s(1, "last_step_index") + s(2, "\(step)")))
    }

    func testReadsUsageFromConversationDatabase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agt-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: dir) }
        let conv = dir.appendingPathComponent("conv"); try FileManager.default.createDirectory(at: conv, withIntermediateDirectories: true)
        func write(_ gens: [[UInt8]]) throws {
            var db: OpaquePointer?; sqlite3_open(conv.appendingPathComponent("a.db").path, &db); defer { sqlite3_close(db) }
            sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS steps(idx integer, metadata blob); CREATE TABLE IF NOT EXISTS gen_metadata(idx integer, data blob); DELETE FROM steps; DELETE FROM gen_metadata", nil, nil, nil)
            func put(_ t: String, _ c: String, _ n: Int, _ d: [UInt8]) { sqlite3_exec(db, "INSERT INTO \(t)(idx,\(c)) VALUES(\(n),x'\(d.map { String(format: "%02x", $0) }.joined())')", nil, nil, nil) }
            for n in 0..<6 { put("steps", "metadata", n, b(1, i(1, 1_797_000_000 + n * 60))) }
            for (n, g) in gens.enumerated() { put("gen_metadata", "data", n, g) }
        }
        let store = try Store(url: dir.appendingPathComponent("t.sqlite"))
        try write([gen("r1", step: 0, input: 100_000, cached: 1_000_000, output: 10_000)]); try AntigravityScanner.scan(into: store, root: conv)
        try write([gen("r1", step: 0, input: 100_000, cached: 1_000_000, output: 10_000), gen("r2", step: 3, input: 50_000, cached: 0, output: 0)]); try AntigravityScanner.scan(into: store, root: conv)
        let r = try Report.build(store)
        // 0.4 + 0.2 + 0.2, plus 0.2; the model number 1427 must not count as tokens
        XCTAssertEqual(r.total(from: 0, source: .antigravity), 1.0, accuracy: 1e-9)
        XCTAssertEqual(r.points.filter { $0.source == .antigravity }.reduce(0) { $0 + $1.tokens }, 1_160_000)
        XCTAssertEqual(r.earliest { $0 == .antigravity }, 1_797_000_060_000)
        XCTAssertEqual(r.estimated(from: 0, source: .antigravity), 0)
    }

    func testFlashPriceDoublesInNewYear() {
        let old = JSONLScanner.parseDate("2026-12-31T23:59:59Z")!
        XCTAssertEqual(GeminiPricing.cost(model: "gemini-3.8-flash", ts: old, input: 1_000_000, cached: 0, output: 0), 0.75)
        XCTAssertEqual(GeminiPricing.cost(model: "gemini-3.8-flash", ts: old + 1000, input: 1_000_000, cached: 0, output: 0), 1.50)
        // Claude models in Antigravity cost what Claude costs
        XCTAssertEqual(GeminiPricing.cost(model: "claude-opus-5-6", ts: old, input: 0, cached: 0, output: 1_000_000), 20)
        XCTAssertNil(GeminiPricing.cost(model: "gemini-9-xenon", ts: old, input: 1, cached: 0, output: 0))
    }

    // MARK: Account limits

    private func temp() throws -> (URL, Store) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agq-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (dir, try Store(url: dir.appendingPathComponent("t.sqlite")))
    }

    func testLimitsShowTheLatestSampleUntilTheyReset() throws {
        let (_, store) = try temp(), reset = JSONLScanner.parseDate("2026-12-31T09:33:07Z")!
        func reply(_ f: Double?) -> [String: Any] { ["response": ["groups": [["buckets": [["bucketId": "gemini-weekly", "resetTime": "2026-12-31T09:33:07Z"].merging(f.map { ["remainingFraction": $0] } ?? [:]) { $1 } as [String: Any], ["bucketId": "gemini-5h", "remainingFraction": 1]]]]]] }
        XCTAssertTrue(try AntigravityQuota.save(reply(0.75), at: 1, store)); XCTAssertEqual(try AntigravityQuota.status(store, now: reset - 1).week, 25)
        // A missing fraction means zero is left; an untouched limit has no reset time and is not shown
        XCTAssertTrue(try AntigravityQuota.save(reply(nil), at: 2, store))
        let s = try AntigravityQuota.status(store, now: reset - 1); XCTAssertEqual(s.week, 100); XCTAssertEqual(s.weekReset, reset); XCTAssertNil(s.five)
        XCTAssertNil(try AntigravityQuota.status(store, now: reset + 1).week)
        XCTAssertFalse(try AntigravityQuota.save(["response": [:]], at: 3, store))
    }

    /// The token may only go to the local port of the trusted process named in the daemon file: no redirects, no strangers, no copy in the database.
    func testTokenStaysLocal() async throws {
        let (dir, store) = try temp(); let hub = dir.appendingPathComponent("daemon"); try FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
        final class Box: @unchecked Sendable { let lock = NSLock(); private var a: [String] = []; func add(_ s: String) { lock.withLock { a.append(s) } }; var all: [String] { lock.withLock { a } } }
        func serve(_ reply: @escaping @Sendable () -> String) async throws -> (NWListener, Int, Box) {
            let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let l = try NWListener(using: p), box = Box()
            l.newConnectionHandler = { c in
                c.start(queue: .global())
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, _, _ in box.add(String(decoding: d ?? Data(), as: UTF8.self)); c.send(content: Data(reply().utf8), completion: .contentProcessed { _ in c.cancel() }) }
            }
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in l.stateUpdateHandler = { if case .ready = $0 { l.stateUpdateHandler = nil; k.resume() } }; l.start(queue: .global()) }
            return (l, Int(l.port!.rawValue), box)
        }
        func http(_ status: String, _ body: String = "", _ extra: String = "") -> String { "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\(extra)\r\n\(body)" }
        func daemon(_ port: Int) throws { try Data(#"{"pid":4242,"httpPort":\#(port),"csrfToken":"SECRET-1"}"#.utf8).write(to: hub.appendingPathComponent("hub.json")) }
        let ok = http("200 OK", #"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-weekly","remainingFraction":0.9,"resetTime":"2026-12-31T09:33:07Z"}]}]}}"#)

        let (elsewhere, other, stolen) = try await serve { ok }, (jump, jumpPort, _) = try await serve { http("307 Temporary Redirect", "", "Location: http://127.0.0.1:\(other)/x\r\n") }, (good, port, seen) = try await serve { ok }
        defer { [elsewhere, jump, good].forEach { $0.cancel() } }
        try daemon(port)
        let unknown = try await AntigravityQuota.refresh(store, dir: hub, trusted: { _ in false }); XCTAssertFalse(unknown); XCTAssertEqual(seen.all, [])
        let done = try await AntigravityQuota.refresh(store, dir: hub, trusted: { $0 == 4242 }); XCTAssertTrue(done)
        XCTAssertEqual(seen.all.count, 1); XCTAssertTrue(seen.all[0].hasPrefix("POST \(AntigravityQuota.method) ")); XCTAssertTrue(seen.all[0].contains("SECRET-1"))
        try daemon(jumpPort)
        do { _ = try await AntigravityQuota.refresh(store, dir: hub, trusted: { _ in true }); XCTFail("should have thrown") } catch { XCTAssertTrue(error.localizedDescription.contains("307")); XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
        XCTAssertEqual(stolen.all, [])
        var n = 0; try store.run("SELECT COUNT(*) FROM ag_limits") { n = $0.int(0) }; XCTAssertEqual(n, 1)
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) where f.hasPrefix("t.sqlite") { XCTAssertNil(try Data(contentsOf: dir.appendingPathComponent(f)).range(of: Data("SECRET-1".utf8))) }
        XCTAssertFalse(AntigravityQuota.isAntigravity(getpid()))
    }
}
