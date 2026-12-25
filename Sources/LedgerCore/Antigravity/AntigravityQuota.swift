import Darwin
import Foundation

public struct AntigravityStatus: Sendable { public var week: Double?, weekReset: Int?, five: Double?, fiveReset: Int? }

/// How much of the account's Gemini quota is used, across every device. Percentages only: the service reports no token counts,
/// so nothing here is ever turned into money.
///
/// The numbers come from the local service that a running Antigravity app exposes. It wants an access token that Antigravity
/// writes to `~/.gemini/antigravity/daemon/`, so this is off until the user turns it on. The token is read fresh for every
/// request, stays in memory, goes to 127.0.0.1 only, and is never written to the database or a log.
public enum AntigravityQuota {
    public static var dir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/daemon") }
    static let method = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"

    /// A stale file may point at a port that some other program owns by now. Only send the token if the process is still Antigravity.
    public static func isAntigravity(_ pid: Int32) -> Bool {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 && String(cString: b).contains("/Antigravity.app/")
    }

    /// No proxies and no redirects, so the token cannot leave this Mac.
    private final class Local: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    /// Returns false when Antigravity is not running.
    @discardableResult
    public static func refresh(_ store: Store, dir: URL = dir, trusted: (Int32) -> Bool = isAntigravity) async throws -> Bool {
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where n.hasSuffix(".json") {
            guard let f = try? Data(contentsOf: dir.appendingPathComponent(n)), let d = try? JSONSerialization.jsonObject(with: f) as? [String: Any],
                  let pid = d["pid"] as? Int, let port = d["httpPort"] as? Int, let token = d["csrfToken"] as? String, trusted(Int32(truncatingIfNeeded: pid)) else { continue }
            var q = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(method)")!, timeoutInterval: 20)
            q.httpMethod = "POST"; q.httpBody = Data("{}".utf8)
            for (k, v) in ["Content-Type": "application/json", "Connect-Protocol-Version": "1", "x-codeium-csrf-token": token] { q.setValue(v, forHTTPHeaderField: k) }
            let c = URLSessionConfiguration.ephemeral
            c.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
            let session = URLSession(configuration: c, delegate: Local(), delegateQueue: nil); defer { session.finishTasksAndInvalidate() }
            let (data, r) = try await session.data(for: q)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw LedgerError("quota service returned \((r as? HTTPURLResponse)?.statusCode ?? 0)") }
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], try save(o, at: Int(Date().timeIntervalSince1970 * 1000), store) else { throw LedgerError("quota service changed its reply format") }
            return true
        }
        return false
    }

    /// Returns false for an unknown format. A quota that has not been touched yet has no reset time and needs no row.
    static func save(_ o: [String: Any], at ts: Int, _ store: Store) throws -> Bool {
        guard let groups = (o["response"] as? [String: Any])?["groups"] as? [[String: Any]] else { return false }
        let buckets = groups.flatMap { ($0["buckets"] as? [[String: Any]]) ?? [] }
        guard buckets.contains(where: { $0["bucketId"] as? String == "gemini-weekly" }) else { return false }
        for b in buckets {
            guard let id = b["bucketId"] as? String, let reset = JSONLScanner.parseDate(b["resetTime"] as? String) else { continue }
            // Protobuf JSON leaves out fields that are zero: a missing fraction means nothing is left
            try store.run("INSERT OR REPLACE INTO ag_limits VALUES(?,?,?,?)", [id, ts, 1 - (CloudIngest.dbl(b["remainingFraction"]) ?? 0), reset])
        }
        return true
    }

    static func status(_ store: Store, now: Int) throws -> AntigravityStatus {
        var s = AntigravityStatus()
        try store.run("SELECT bucket,used,reset FROM ag_limits WHERE reset>?", [now]) {
            switch $0.string(0) {
            case "gemini-weekly": s.week = $0.double(1) * 100; s.weekReset = $0.int(2)
            case "gemini-5h": s.five = $0.double(1) * 100; s.fiveReset = $0.int(2)
            default: break
            }
        }
        return s
    }
}
