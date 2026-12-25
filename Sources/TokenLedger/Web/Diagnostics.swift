import Foundation
import LedgerCore

/// These services are undocumented and can change at any time. The log holds status codes and field names, never any content.
enum Diagnostics {
    static let url = Store.defaultURL.deletingLastPathComponent().appendingPathComponent("diagnostics.log")
    nonisolated(unsafe) private static var seen = Set<String>()
    static func log(_ s: String) {
        let line = Data("\(Date().formatted(.iso8601)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; let n = (try? h.seekToEnd()) ?? 0; if n > 512_000 { try? h.truncate(atOffset: 0) }; try? h.write(contentsOf: line) }
        else { try? line.write(to: url) }
    }
    static func shape(_ path: String, _ o: Any) {
        guard seen.insert(path).inserted else { return }
        func d(_ v: Any, _ n: Int) -> String {
            switch v {
            case let a as [Any]: return "[\(a.count)]" + (n > 0 ? (a.first.map { d($0, n - 1) } ?? "") : "")
            case let m as [String: Any]: return n > 0 ? "{" + m.keys.sorted().prefix(60).map { "\($0):\(d(m[$0]!, n - 1))" }.joined(separator: ",") + "}" : "{\(m.count)}"
            case is String: return "s"; case is NSNumber: return "n"; default: return "-"
            }
        }
        log("200 \(path) \(String(d(o, 4).prefix(4000)))")
    }
}
