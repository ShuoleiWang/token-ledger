import AppKit
import LedgerCore
import WebKit

/// Talks to claude.ai through a web view session of its own. The user signs in inside a window, and the session only exists in this app's
/// WebKit data. Cookies of browsers or of the Claude desktop app are never read. Sends GET requests only.
@MainActor
final class ClaudeWeb: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    enum Failure: LocalizedError {
        case signedOut, challenge, timeout(String), http(Int, String), badReply(String)
        var errorDescription: String? {
            switch self {
            case .signedOut: L("Your %@ sign-in has expired. Please sign in again.", "claude.ai")
            case .challenge: L("%@ wants to check that you are human. Open the sign-in window once more to finish.", "claude.ai")
            case .timeout(let p): L("%@ did not respond (%@)", "claude.ai", p)
            case .http(let c, let p): L("%@ returned an error (%@)", "claude.ai", "\(c), \(p)")
            case .badReply(let p): L("%@ returned something unexpected (%@)", "claude.ai", p)
            }
        }
    }

    private var worker: WKWebView?
    private var ready: CheckedContinuation<Void, Error>?
    private var window: NSWindow?
    private var popups: [NSWindow] = []
    private var poll: Task<Void, Never>?
    var onSignedIn: (() -> Void)?

    private func configuration() -> WKWebViewConfiguration { let c = WKWebViewConfiguration(); c.websiteDataStore = .default(); return c }

    // MARK: Sign-in

    func showLogin() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let v = WKWebView(frame: .init(x: 0, y: 0, width: 520, height: 720), configuration: configuration())
        v.uiDelegate = self
        let w = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = L("Sign in to %@", "claude.ai"); w.contentView = v; w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        window = w
        v.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        poll = Task { [weak self, weak v] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let v, v.url?.host == "claude.ai" else { continue }
                if let r = try? await self.fetch("/api/organizations", in: v), !Self.orgs(r).isEmpty { self.window?.close(); self.onSignedIn?(); return }
            }
        }
    }

    func windowWillClose(_ n: Notification) {
        if n.object as? NSWindow === window { poll?.cancel(); poll = nil; window = nil; popups.forEach { $0.close() }; popups = [] }
    }

    // Google and Apple sign-in open a new window
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let v = WKWebView(frame: .init(x: 0, y: 0, width: 480, height: 640), configuration: c)
        v.uiDelegate = self
        let w = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = L("Sign in"); w.contentView = v; w.isReleasedWhenClosed = false; w.center(); w.makeKeyAndOrderFront(nil)
        popups.append(w)
        return v
    }
    func webViewDidClose(_ webView: WKWebView) { popups.first { $0.contentView === webView }?.close() }

    func signOut() async {
        let s = WKWebsiteDataStore.default()
        await s.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        worker = nil
    }

    // MARK: Requests

    /// Load a tiny static file of the same origin and fetch from there, instead of loading the whole web app.
    private func prepare() async throws -> WKWebView {
        if let w = worker { return w }
        let v = WKWebView(frame: .zero, configuration: configuration()); v.navigationDelegate = self
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            ready = c; v.load(URLRequest(url: URL(string: "https://claude.ai/robots.txt")!, timeoutInterval: 30))
        }
        worker = v
        return v
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { ready?.resume(); ready = nil }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { ready?.resume(throwing: e); ready = nil }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { ready?.resume(throwing: e); ready = nil }

    private func fetch(_ path: String, headers: [String: String] = [:], timeout: Int = 30, in v: WKWebView) async throws -> Any {
        let js = """
        const c = new AbortController(); const t = setTimeout(() => c.abort(), timeout * 1000);
        try { const r = await fetch(path, {headers, credentials: 'include', signal: c.signal}); return {status: r.status, text: await r.text()}; }
        finally { clearTimeout(t); }
        """
        let r: [String: Any]?
        do { r = try await v.callAsyncJavaScript(js, arguments: ["path": path, "headers": headers, "timeout": timeout], in: nil, contentWorld: .defaultClient) as? [String: Any] }
        catch { throw Failure.timeout(Self.redact(path)) }
        let status = (r?["status"] as? NSNumber)?.intValue ?? 0, text = r?["text"] as? String ?? ""
        let short = Self.redact(path)
        guard status == 200 else {
            Diagnostics.log("\(status) \(short)")
            // The service refuses in JSON. A web page means Cloudflare stepped in, which only the user can clear in the window
            if status == 403 || status == 503, (try? JSONSerialization.jsonObject(with: Data(text.utf8))) == nil { throw Failure.challenge }
            if status == 401 || (status == 403 && path == "/api/organizations") { throw Failure.signedOut }
            throw Failure.http(status, short)
        }
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw Failure.badReply(short) }
        Diagnostics.shape(short, o)
        return o
    }

    func raw(_ path: String, headers: [String: String]) async throws -> Any { try await fetch(path, headers: headers, in: try await prepare()) }

    static func redact(_ p: String) -> String {
        String(p.split(separator: "?")[0]).replacingOccurrences(of: #"[0-9a-f]{8}-[0-9a-f-]{27}|(cse|session)_[A-Za-z0-9]+"#, with: "{id}", options: .regularExpression)
    }
    static func orgs(_ o: Any) -> [[String: Any]] { (o as? [[String: Any]]) ?? [] }
    private static func list(_ o: Any, _ keys: String...) -> [[String: Any]] {
        if let a = o as? [[String: Any]] { return a }
        let d = o as? [String: Any]; for k in ["data"] + keys { if let a = d?[k] as? [[String: Any]] { return a } }
        return []
    }

    // MARK: Sync

    /// Limits, the list of chats and cloud sessions, then transcripts and usage of whatever changed.
    func sync(store: Store, progress: @escaping (String) -> Void) async throws {
        defer { worker = nil }        // let go when done, so it does not stay in memory
        let v = try await prepare()
        let orgs = Self.orgs(try await fetch("/api/organizations", in: v))
        guard let org = (orgs.first { ($0["capabilities"] as? [String])?.contains("chat") == true } ?? orgs.first)?["uuid"] as? String else { throw Failure.signedOut }
        let base = "/api/organizations/\(org)"

        if let u = try await fetch(base + "/usage?breakdown=1&skip_spend=1", in: v) as? [String: Any] {
            try CloudIngest.quota(u, at: Int(Date().timeIntervalSince1970 * 1000), origin: "web", store: store)
        }

        progress(L("Reading chats"))
        var chats: [[String: Any]] = []
        for archived in ["false", "true"] {
            var offset = 0
            while offset < 5000 {
                let page = Self.list(try await fetch(base + "/chat_conversations_v2?limit=50&offset=\(offset)&archived=\(archived)", in: v))
                chats += page; offset += page.count
                if page.count < 50 { break }
            }
        }
        try CloudIngest.chatList(chats, store: store)

        progress(L("Reading cloud sessions"))
        let h = ["anthropic-version": "2023-06-01", "anthropic-beta": "ccr-byoc-2025-07-29", "anthropic-client-feature": "ccr", "x-organization-uuid": org]
        let sessions = Self.list(try await fetch("/v1/code/sessions?limit=50", headers: h, in: v), "sessions")
        try CloudIngest.cloudList(sessions, store: store)

        // What needs an update: a newer transcript, or a background session that moved on. The list only shows new messages, while subagents
        // may work for hours after the last one, so running sessions and those of the last day are always looked at
        var fetched: [String: Int] = [:], seen: [String: (read: Int, running: Bool)] = [:]
        try store.run("SELECT id,fetched FROM chats UNION ALL SELECT id,fetched FROM cloud") { fetched[$0.string(0)] = $0.int(1) }
        try store.run("SELECT session,read,running FROM session_state") { seen[$0.string(0)] = ($0.int(1), $0.int(2) == 1) }
        let recent = Int(Date().timeIntervalSince1970 * 1000) - 86_400_000
        var jobs: [(String, () async throws -> Void)] = []
        for s in sessions where s["environment_kind"] as? String != "bridge" {
            guard let id = s["id"] as? String, let updated = JSONLScanner.parseDate(s["updated_at"] as? String) else { continue }
            let k = CloudIngest.sessionKey(id), x = seen[k]
            if updated > (fetched[k] ?? 0) + 1000 || x?.running == true || (x == nil && updated > recent) { jobs.append(("cloud session", { try await self.follow(session: k, chat: false, updated: updated, headers: h, in: v, store: store) })) }
        }
        for c in chats {
            guard let id = c["uuid"] as? String, let updated = JSONLScanner.parseDate(c["updated_at"] as? String) else { continue }
            if let session = c["workspace_session_id"] as? String {
                let k = CloudIngest.sessionKey(session), x = seen[k]
                if (x?.read ?? 0) < updated || x?.running == true || updated > recent { jobs.append(("chat usage", { try await self.follow(session: k, chat: true, updated: updated, headers: h, in: v, store: store) })) }
            }
            if updated > (fetched[id] ?? 0) + 1000 {
                jobs.append(("transcript", {
                    guard let d = try await self.fetch(base + "/chat_conversations/\(id)?tree=True&rendering_mode=messages&render_all_tools=true", timeout: 120, in: v) as? [String: Any],
                          let msgs = d["chat_messages"] as? [[String: Any]] else { return }
                    let model = c["model"] as? String ?? d["model"] as? String ?? "", title = c["name"] as? String ?? "", hub = c["workspace_session_id"] is String
                    let created = JSONLScanner.parseDate(c["created_at"] as? String)
                    try await Task.detached { try CloudIngest.chat(id: id, title: title, model: model, hub: hub, created: created, updated: updated, messages: msgs, store: store) }.value
                }))
            }
        }
        try await run(jobs, progress)
    }

    /// Three at a time. A single failure is logged and the rest goes on; only an expired sign-in or a challenge stops everything.
    private func run(_ jobs: [(String, () async throws -> Void)], _ progress: @escaping (String) -> Void) async throws {
        var next = 0, done = 0, fatal: Error?
        func worker() async {
            while fatal == nil, next < jobs.count {
                let (name, job) = jobs[next]; next += 1
                do { try await job() }
                catch let e as Failure { if case .signedOut = e { fatal = e } else if case .challenge = e { fatal = e } else { Diagnostics.log("\(name): \(e.localizedDescription)") } }
                catch { Diagnostics.log("\(name): \(error.localizedDescription)") }
                done += 1; progress(L("Syncing %@", "claude.ai") + " \(done)/\(jobs.count)")
            }
        }
        let workers = (0..<3).map { _ in Task { await worker() } }
        for w in workers { await w.value }
        if let fatal { throw fatal }
    }

    /// Reads the official total of a background session, then its events back to the last look. The first time there is no last look; then back to the
    /// last total known from before, or to the start of the current round. Long sessions have thousands of events, hence the cap.
    private func follow(session key: String, chat: Bool, updated: Int, headers: [String: String], in v: WKWebView, store: Store) async throws {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let r = try await fetch("/v1/code/sessions/cse_\(key)", headers: headers, in: v) as? [String: Any], x = (r?["response_shape"] as? [String: Any]) ?? r
        let meta = x?["external_metadata"] as? [String: Any], running = x?["worker_status"] as? String == "running", cost = ((meta?["usage"] as? [String: Any])?["cost_usd"] as? NSNumber)?.doubleValue
        if cost == nil { Diagnostics.log("no usage in the session metadata") }

        var seen = (read: 0, to: 0, running: false), total: Double?, known = 0
        try store.run("SELECT read,seen_to,running FROM session_state WHERE session=?", [key]) { seen = ($0.int(0), $0.int(1), $0.int(2) == 1) }
        try store.run("SELECT cost FROM session_usage WHERE session=? ORDER BY ts DESC LIMIT 1", [key]) { total = $0.double(0) }
        var events: [[String: Any]] = [], oldest = max(1, seen.to)
        // Nothing moved since the last look
        if running || seen.running || seen.read < updated || cost != total {
            try store.run("SELECT MAX(COALESCE((SELECT MAX(ts) FROM cloud_results WHERE session=?1),0), COALESCE((SELECT MIN(COALESCE(anchor,ts)) FROM session_usage WHERE session=?1 AND cost=(SELECT MAX(cost) FROM session_usage WHERE session=?1 AND cost<?2)),0))", [key, (cost ?? total ?? 0) - 1e-6]) { known = $0.int(0) }
            let stop = seen.to > 0 ? seen.to : known
            var cursor: String?, limit = 50, marks = 0
            for page in 0..<80 {
                let q = cursor.map { "&cursor=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? ""
                // An event may carry a huge tool result: on a timeout, halve the page and retry
                var r: [String: Any]?
                while true {
                    do { r = try await fetch("/v1/code/sessions/cse_\(key)/events?limit=\(limit)&sort_order=desc\(q)", headers: headers, in: v) as? [String: Any]; break }
                    catch Failure.timeout where limit > 12 { limit /= 2 }
                }
                let batch = Self.list(r as Any, "events")
                for e in batch {
                    guard var m = e["payload"] as? [String: Any], let t = m["type"] as? String, ["assistant", "result", "rate_limit_event"].contains(t) || m["subtype"] as? String == "init" else { continue }
                    m["created_at"] = e["created_at"]; events.append(m)
                    if t == "result" || t == "system" { marks += 1 }
                }
                if let o = JSONLScanner.parseDate(batch.last?["created_at"] as? String) { oldest = o }
                guard let n = r?["next_cursor"] as? String, !n.isEmpty, n != cursor, !batch.isEmpty else { oldest = 0; break }
                if stop > 0 ? oldest <= stop : marks > 0 && page >= (chat ? 1 : 5) { break }
                cursor = n
            }
        }
        // Events first: when they fail to come, the next sync starts over
        try CloudIngest.cloudEvents(session: key, events: events, fetched: updated, chat: chat, store: store)
        try CloudIngest.session(key, metadata: meta, running: running, events: events, oldest: oldest, at: now, store: store)
    }
}
