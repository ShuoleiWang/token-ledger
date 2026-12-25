import AppKit
import Combine
import LedgerCore
import ServiceManagement
import SwiftUI

/// Settings that survive a restart. Without defaults to write to, as in screenshots and the demo, they last as long as the app runs.
@MainActor
final class Settings: ObservableObject {
    private let d: UserDefaults?
    init(_ d: UserDefaults? = .standard) {
        self.d = d
        language = d?.string(forKey: "language").flatMap(Language.init) ?? .english
        currency = d?.string(forKey: "currency") ?? "USD"
        darkCard = d?.bool(forKey: "darkCard") ?? false
        estimates = d?.object(forKey: "estimates") as? Bool ?? true
        antigravityLimits = d?.bool(forKey: "antigravityLimits") ?? false
        claude = d?.bool(forKey: "signedIn") ?? false; chatGPT = d?.bool(forKey: "chatGPT") ?? false; welcomed = d?.bool(forKey: "welcomed") ?? false
        hidden = Set(d?.stringArray(forKey: "hiddenPrompts") ?? [])
        scope = d?.string(forKey: "provider").flatMap(Provider.init); period = d?.string(forKey: "period").flatMap(Period.init) ?? .week
        L10n.use(language)
    }
    /// Someone who never chose starts in English
    @Published var language: Language { didSet { d?.set(language.rawValue, forKey: "language"); L10n.use(language) } }
    @Published var currency: String { didSet { d?.set(currency, forKey: "currency") } }
    /// The share card comes in light and in dark, whatever the Mac is set to
    @Published var darkCard: Bool { didSet { d?.set(darkCard, forKey: "darkCard") } }
    @Published var estimates: Bool { didSet { d?.set(estimates, forKey: "estimates") } }
    @Published var antigravityLimits: Bool { didSet { d?.set(antigravityLimits, forKey: "antigravityLimits") } }
    @Published var claude: Bool { didSet { d?.set(claude, forKey: "signedIn") } }
    @Published var chatGPT: Bool { didSet { d?.set(chatGPT, forKey: "chatGPT") } }
    @Published var welcomed: Bool { didSet { d?.set(welcomed, forKey: "welcomed") } }
    /// Sign-in hints the user has closed
    @Published var hidden: Set<String> { didSet { d?.set(Array(hidden), forKey: "hiddenPrompts") } }
    @Published var scope: Provider? { didSet { d?.set(scope?.rawValue, forKey: "provider") } }
    @Published var period: Period { didSet { d?.set(period.rawValue, forKey: "period") } }
}

@MainActor
final class Model: ObservableObject {
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var summary = Summary()
    @Published private(set) var chats: [ChatRow] = []
    @Published private(set) var rates: ExchangeRates?
    @Published var busy: String?
    @Published var error: String?
    @Published private(set) var updated: Date?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    let settings: Settings, store: Store?
    /// Sign-in hints make no sense on top of made-up data
    let showsPrompts: Bool
    private let web = ClaudeWeb(), openai = ChatGPTWeb()
    /// A new language or currency changes every view, also those that only look at the model
    private var watcher: AnyCancellable?
    private func watch() { watcher = settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() } }
    private var clock: () -> Date = { Date() }
    private var refreshing = false, syncing = false
    /// When each source was last asked, so that every one keeps its own pace
    private var last: [String: Date] = [:]
    private func due(_ k: String, every s: Double) -> Bool { guard Date().timeIntervalSince(last[k] ?? .distantPast) > s else { return false }; last[k] = Date(); return true }

    /// Something is being worked on at claude.ai right now, so look more often
    private var busyChats: Bool { var n = 0; try? store?.run("SELECT COUNT(*) FROM session_state WHERE running=1") { n = $0.int(0) }; return n > 0 }

    init() {
        settings = Settings(); showsPrompts = true
        do { store = try Store() } catch { store = nil; self.error = error.localizedDescription }
        web.onSignedIn = { [weak self] in self?.settings.claude = true; Task { await self?.syncClaude() } }
        openai.onSignedIn = { [weak self] in self?.settings.chatGPT = true; Task { await self?.syncChatGPT() } }
        rates = store.flatMap(ExchangeRates.stored); applyCurrency(); watch()
        Task { [weak self] in
            while let self {
                await self.refresh()
                if self.settings.claude, self.due("claude", every: self.busyChats ? 300 : 600) { await self.syncClaude() }
                if self.settings.chatGPT, self.due("chatgpt", every: 600) { await self.syncChatGPT() }
                if self.settings.currency != "USD", self.due("rates", every: 6 * 3600) { await self.updateRates() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
    /// Fixed data and no background work, for the demo and for screenshots
    init(fixed s: Snapshot, chats c: [ChatRow], settings: Settings, rates: ExchangeRates? = nil, now: Date = Date(), prompts: Bool = false) {
        self.settings = settings; showsPrompts = prompts; clock = { now }; store = nil; snapshot = s; allChats = c; self.rates = rates; updated = now
        applyCurrency(); digest(); watch()
    }

    // MARK: Reading

    func refresh() async {
        guard let store, !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        let first = updated == nil, account = due("codex", every: 600), limits = settings.antigravityLimits && due("antigravity", every: 290)
        do {
            snapshot = try await Task.detached(priority: .utility) { [weak self] in
                var shown = 0
                try JSONLScanner.scan(into: store) { p in
                    // The very first scan reads every log there is, so show how far it got
                    let n = Int(p * 100); if first, n >= shown + 5 { shown = n; Task { @MainActor in self?.busy = L("Reading local logs") + " " + percent(Double(n) / 100) } }
                }
                // One provider failing must not take the others down
                func attempt(_ name: String, _ f: () async throws -> Void) async { do { try await f() } catch { Diagnostics.log("\(name): \(error.localizedDescription)") } }
                await attempt("Claude desktop cache") { try DesktopCache.ingest(into: store) }
                await attempt("Codex logs") { try CodexScanner.scan(into: store) }
                await attempt("Antigravity") { try AntigravityScanner.scan(into: store) }
                if limits { await attempt("Antigravity limits") { try await AntigravityQuota.refresh(store) } }
                if account { await attempt("Codex account") { try CodexAccount.refresh(store) } }
                return try Report.build(store)
            }.value
            updated = Date(); error = nil; digest()
        } catch { self.error = error.localizedDescription }
        if !syncing { busy = nil }
    }

    private func sync(_ name: String, _ work: () async throws -> Void, failed: (Error) -> Void) async {
        guard !syncing else { return }
        syncing = true; busy = L("Syncing %@", name); defer { syncing = false; busy = nil }
        do { try await work(); await refresh() } catch { failed(error); self.error = error.localizedDescription; Diagnostics.log("\(name): \(error.localizedDescription)") }
    }
    private func syncClaude() async {
        guard let store else { return }
        await sync("claude.ai") { try await web.sync(store: store) { [weak self] in self?.busy = $0 } } failed: {
            if let f = $0 as? ClaudeWeb.Failure { switch f { case .signedOut, .challenge: settings.claude = false; default: break } }
        }
    }
    private func syncChatGPT() async {
        guard let store else { return }
        await sync("ChatGPT") { try await openai.sync(store: store) { busy = $0 } } failed: {
            if let f = $0 as? ChatGPTWeb.Failure { switch f { case .signedOut, .challenge: settings.chatGPT = false; default: break } }
        }
    }
    func refreshAll() { last = [:]; Task { await refresh(); if settings.claude { last["claude"] = Date(); await syncClaude() }; if settings.chatGPT { last["chatgpt"] = Date(); await syncChatGPT() } } }

    // MARK: Accounts

    func signIn(_ p: Provider) { if p == .claude { web.showLogin() } else if p == .codex { openai.showLogin() } }
    func signOut(_ p: Provider) {
        Task { if p == .claude { await web.signOut(); settings.claude = false } else if p == .codex { await openai.signOut(); settings.chatGPT = false } }
    }
    func setAntigravityLimits(_ on: Bool) { settings.antigravityLimits = on; if on { last["antigravity"] = nil; Task { await refresh() } } }

    // MARK: What the panel shows

    private var allChats: [ChatRow]?
    func digest() {
        summary = Summary(snapshot, provider: settings.scope, period: settings.period, estimates: settings.estimates, now: clock())
        chats = allChats ?? store.flatMap { try? Report.topChats($0, snapshot, from: Int(summary.start.timeIntervalSince1970 * 1000), limit: 5) } ?? []
    }
    func show(_ p: Provider?) { withAnimation(.snappy(duration: 0.25)) { settings.scope = p; digest() } }
    func show(_ p: Period) { withAnimation(.snappy(duration: 0.25)) { settings.period = p; digest() } }
    func setEstimates(_ on: Bool) { settings.estimates = on; digest() }

    /// How tall the panel may get on the display it opens on
    @Published var room = Double.infinity

    /// Claude usage on other computers below this amount would drown in the rounding of the limits. Nil when some was found, or when nothing can be said
    var unseen: Double? {
        guard summary.sources[.other] == nil else { return nil }
        let from = Int(summary.start.timeIntervalSince1970 * 1000), a = snapshot.otherFloor.filter { $0.ts >= from }
        return a.isEmpty ? nil : a.reduce(0) { $0 + $1.cost }
    }
    var limits: [(provider: Provider, five: Double?, fiveReset: Int?, week: Double?, weekReset: Int?)] {
        let s = snapshot, c = s.codex, g = s.antigravity
        return [(.claude, s.five, s.fiveReset, s.week, s.weekReset), (.codex, c.five, c.fiveReset, c.week, c.weekReset), (.antigravity, g.five, g.fiveReset, g.week, g.weekReset)]
            .filter { ($0.1 != nil || $0.3 != nil) && (settings.scope == nil || settings.scope == $0.0) }
    }
    var unpriced: [String] {
        let s = snapshot; func on(_ p: Provider) -> Bool { settings.scope == nil || settings.scope == p }
        return (on(.claude) ? s.unpricedModels : []) + (on(.codex) ? s.codex.unpriced : []) + (on(.antigravity) ? s.antigravityUnpriced : [])
    }

    // MARK: Currency

    var currencies: [String] { rates?.currencies ?? Array(Set(["USD", settings.currency])).sorted() }
    func setCurrency(_ c: String) { settings.currency = c; applyCurrency(); if c != "USD", rates == nil { Task { await updateRates() } } }
    /// Without a rate, amounts stay in dollars rather than showing a wrong number
    private func applyCurrency() {
        if let r = rates?.perDollar(settings.currency) { Money.code = settings.currency; Money.rate = r } else { Money.code = "USD"; Money.rate = 1 }
        objectWillChange.send()
    }
    func updateRates() async {
        guard let store else { return }
        do { rates = try await ExchangeRates.refresh(store); applyCurrency() } catch { Diagnostics.log("exchange rates: \(error.localizedDescription)"); if rates == nil { self.error = L("Exchange rates are not available right now. Showing US dollars.") } }
    }

    // MARK: Data

    func toggleLaunchAtLogin() {
        do { if launchAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } } catch { self.error = error.localizedDescription }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
    var extraFolders: [String] { store.map(JSONLScanner.extraRoots) ?? [] }
    private func setFolders(_ a: Set<String>) { guard let store else { return }; try? JSONLScanner.setExtraRoots(a.sorted(), store); objectWillChange.send(); Task { await refresh() } }
    func removeFolder(_ f: String) { setFolders(Set(extraFolders).subtracting([f])) }
    func addFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.showsHiddenFiles = true
        p.message = L("Choose a log folder copied from another computer: .claude/projects or .codex/sessions")
        if p.runModal() == .OK, let u = p.url { setFolders(Set(extraFolders).union([u.path])) }
    }
    func export() {
        let p = NSSavePanel(); p.nameFieldStringValue = "token-ledger.csv"; p.allowedContentTypes = [.commaSeparatedText]
        if p.runModal() == .OK, let u = p.url { do { try Report.csv(snapshot).write(to: u, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription } }
    }
}
