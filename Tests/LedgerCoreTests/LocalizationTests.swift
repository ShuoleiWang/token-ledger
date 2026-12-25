import XCTest

/// Every string of the app must exist in every language, with the same placeholders.
final class LocalizationTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func placeholders(_ s: String) -> [String] {
        let r = try! NSRegularExpression(pattern: #"%(?:(\d)\$)?([@d])"#), n = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: n.length)).enumerated().map { i, m in (m.range(at: 1).location == NSNotFound ? "\(i + 1)" : n.substring(with: m.range(at: 1))) + n.substring(with: m.range(at: 2)) }.sorted()
    }

    func testAllLanguagesAreComplete() throws {
        var used = Set<String>()
        let pattern = try NSRegularExpression(pattern: #"\bL\("((?:[^"\\]|\\.)*)""#)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent("Sources/TokenLedger"), includingPropertiesForKeys: nil))
        for case let f as URL in files where f.pathExtension == "swift" {
            let s = try String(contentsOf: f, encoding: .utf8), n = s as NSString
            for m in pattern.matches(in: s, range: NSRange(location: 0, length: n.length)) { used.insert(n.substring(with: m.range(at: 1))) }
        }
        XCTAssertGreaterThan(used.count, 80)
        let languages = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Localization"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "lproj" }
        XCTAssertGreaterThanOrEqual(languages.count, 11)
        for l in languages {
            let t = try XCTUnwrap(NSDictionary(contentsOf: l.appendingPathComponent("Localizable.strings")) as? [String: String]), name = l.lastPathComponent
            XCTAssertEqual(used.subtracting(t.keys).sorted(), [], "missing in \(name)")
            XCTAssertEqual(Set(t.keys).subtracting(used).sorted(), [], "no longer used, but still in \(name)")
            for (k, v) in t { XCTAssertFalse(v.isEmpty, "\(name): \(k)"); if !placeholders(k).isEmpty { XCTAssertEqual(placeholders(k), placeholders(v), "\(name): \(k)") } }
        }
    }
}
