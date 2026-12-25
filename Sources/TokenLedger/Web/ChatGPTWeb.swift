import AppKit
import LedgerCore
import WebKit

/// Reads the account-wide numbers of the ChatGPT usage page, which show what Codex used on other devices.
/// The user signs in inside a window of this app; the session is stored separately from the one for Claude. The access token the service wants
/// is fetched and used inside the web page only: it never reaches the app or the disk. Sends GET requests only.
@MainActor
final class ChatGPTWeb: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    enum Failure: LocalizedError {
        case signedOut, challenge, failed(String)
        var errorDescription: String? {
            switch self {
            case .signedOut: L("Your %@ sign-in has expired. Please sign in again.", "ChatGPT")
            case .challenge: L("%@ wants to check that you are human. Open the sign-in window once more to finish.", "ChatGPT")
            case .failed(let m): L("%@ returned something unexpected (%@)", "ChatGPT", m)
            }
        }
    }
    private static let storeID = UUID(uuidString: "6E0C6B0E-52E1-4B6B-9C55-3B0B7F2C7A10")!
    private var window: NSWindow?, popups: [NSWindow] = [], poll: Task<Void, Never>?
    private var ready: CheckedContinuation<Void, Error>?
    var onSignedIn: (() -> Void)?

    private func view(_ size: NSSize) -> WKWebView {
        let c = WKWebViewConfiguration(); c.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.storeID)
        let v = WKWebView(frame: .init(origin: .zero, size: size), configuration: c); v.uiDelegate = self; return v
    }

    func showLogin() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let v = view(.init(width: 520, height: 720)), w = panel(v, L("Sign in to %@", "ChatGPT"))
        w.delegate = self; window = w
        v.load(URLRequest(url: URL(string: "https://chatgpt.com/auth/login")!))
        NSApp.activate(ignoringOtherApps: true)
        poll = Task { [weak self, weak v] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let v, v.url?.host == "chatgpt.com" else { continue }
                let js = "try { const r = await fetch('/api/auth/session', {credentials: 'include'}); return !!(await r.json()).accessToken } catch { return false }"
                if (try? await v.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .defaultClient)) as? Bool == true { self.window?.close(); self.onSignedIn?(); return }
            }
        }
    }
    private func panel(_ v: WKWebView, _ title: String) -> NSWindow {
        let w = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = title; w.contentView = v; w.isReleasedWhenClosed = false; w.center(); w.makeKeyAndOrderFront(nil); return w
    }
    func windowWillClose(_ n: Notification) { if n.object as? NSWindow === window { poll?.cancel(); poll = nil; window = nil; popups.forEach { $0.close() }; popups = [] } }
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let v = WKWebView(frame: .init(x: 0, y: 0, width: 480, height: 640), configuration: c); v.uiDelegate = self; popups.append(panel(v, L("Sign in"))); return v
    }
    func webViewDidClose(_ webView: WKWebView) { popups.first { $0.contentView === webView }?.close() }
    func signOut() async { let s = WKWebsiteDataStore(forIdentifier: Self.storeID); await s.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { ready?.resume(); ready = nil }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { ready?.resume(throwing: e); ready = nil }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { ready?.resume(throwing: e); ready = nil }

    private func get(_ path: String, _ v: WKWebView) async throws -> [String: Any] {
        let js = """
        const c = new AbortController(); const t = setTimeout(() => c.abort(), 30000);
        try {
          const s = await fetch('/api/auth/session', {credentials: 'include', signal: c.signal}); const x = await s.text(); let j;
          try { j = JSON.parse(x) } catch { return {status: -1, text: ''} }
          if (!j.accessToken) return {status: 401, text: ''};
          const h = {Authorization: 'Bearer ' + j.accessToken, 'x-openai-codex-usage-categories': '1'}; if (j.account && j.account.id) h['ChatGPT-Account-Id'] = j.account.id;
          const r = await fetch(path, {headers: h, credentials: 'include', signal: c.signal}); return {status: r.status, text: await r.text()};
        } finally { clearTimeout(t) }
        """
        let short = ClaudeWeb.redact(path)
        let r: [String: Any]
        do { r = try await v.callAsyncJavaScript(js, arguments: ["path": path], in: nil, contentWorld: .defaultClient) as? [String: Any] ?? [:] }
        catch { throw Failure.failed("no response, \(short): \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)") }
        let status = (r["status"] as? NSNumber)?.intValue ?? 0, text = r["text"] as? String ?? "", o = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        if status != 200 { Diagnostics.log("\(status) \(short)") }
        if status == 401 { throw Failure.signedOut }
        if status == -1 || (status == 403 && o == nil) { throw Failure.challenge }
        guard status == 200, let d = o as? [String: Any] else { throw Failure.failed("\(status), \(short)") }
        Diagnostics.shape(short, d)
        return d
    }

    /// The first sync fetches everything the service keeps (about 90 days), later ones only the last few days.
    func sync(store: Store, progress: (String) -> Void) async throws {
        let v = view(.zero); v.navigationDelegate = self
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in ready = c; v.load(URLRequest(url: URL(string: "https://chatgpt.com/robots.txt")!, timeoutInterval: 30)) }
        var have = 0
        try store.run("SELECT COALESCE(MAX(day),0) FROM cx_share") { have = $0.int(0) }
        let today = Int(Date().timeIntervalSince1970) / 86_400
        // Newest first; after an interruption the next sync starts over
        let stop = try store.meta("cx_share_full") == "1" ? min(today, have) - 3 : today - 119
        func day(_ d: Int) -> String { Date(timeIntervalSince1970: Double(d) * 86_400).formatted(.iso8601.year().month().day()) }
        var end = today
        while end >= stop {
            let begin = max(stop, end - 29)
            progress(L("Syncing %@", "ChatGPT") + " \(day(begin))")
            let d = try await get("/backend-api/wham/usage/daily-token-usage-breakdown?start_date=\(day(begin))&end_date=\(day(end))&group_by=day", v)
            guard try CodexAccount.share(d, store) else { throw Failure.failed("usage is now in \(d["units"] ?? "unknown units")") }
            end = begin - 1
            try await Task.sleep(for: .milliseconds(300))
        }
        try store.setMeta("cx_share_full", "1")
    }
}
