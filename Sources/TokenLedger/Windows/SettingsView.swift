import LedgerCore
import SwiftUI

struct SettingsView: View {
    enum Tab: String, CaseIterable { case general, accounts, data, about
        var title: String { switch self { case .general: L("General"); case .accounts: L("Accounts"); case .data: L("Data"); case .about: L("About") } }
        var symbol: String { switch self { case .general: "slider.horizontal.3"; case .accounts: "person.crop.circle"; case .data: "tray.full"; case .about: "info.circle" } }
    }
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    @State var tab = Tab.general

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) { ForEach(Tab.allCases, id: \.self) { t in tabButton(t) } }.padding(.top, 34).padding(.bottom, 4).frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 10) { switch tab { case .general: general; case .accounts: accounts; case .data: data; case .about: AboutView() }; Spacer(minLength: 0) }
                .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 540, height: 430).background(Theme.ground).foregroundStyle(Theme.ink).font(Theme.body).tint(Theme.knob).environment(\.locale, L10n.locale)
    }
    private func tabButton(_ t: Tab) -> some View {
        Button { tab = t } label: {
            VStack(spacing: 4) { Image(systemName: t.symbol).font(.system(size: 17)).frame(height: 20); Text(t.title).font(.system(size: 11, weight: tab == t ? .semibold : .regular)).lineLimit(1) }
                .frame(width: 88, height: 48).foregroundStyle(tab == t ? Theme.ink : Theme.soft).background(tab == t ? Theme.tile : .clear, in: .rect(cornerRadius: 10, style: .continuous)).contentShape(.rect)
        }.buttonStyle(.plain)
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Group {
            row(L("Language")) { Picker("", selection: $settings.language) { ForEach(Language.allCases) { Text($0.name).tag($0) } }.labelsHidden().fixedSize() }
            line
            row(L("Currency"), Money.code != "USD" ? L("Converted from US dollars at the European Central Bank rate of %@", rateDate) : L("API list prices are in US dollars")) {
                Picker("", selection: Binding(get: { settings.currency }, set: { m.setCurrency($0) })) { ForEach(m.currencies, id: \.self) { Text("\($0) · \(Money.name($0))").tag($0) } }.labelsHidden().frame(maxWidth: 210).fixedSize()
            }
        }.modifier(Block())
        Group {
            row(L("Open at login")) { Toggle("", isOn: Binding(get: { m.launchAtLogin }, set: { _ in m.toggleLaunchAtLogin() })).labelsHidden().toggleStyle(.switch).controlSize(.small) }
            line
            row(L("Include estimated usage"), L("Some usage on other devices can only be estimated. Turn this off to see measured amounts only.")) { Toggle("", isOn: Binding(get: { settings.estimates }, set: { m.setEstimates($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small) }
        }.modifier(Block())
    }
    private var rateDate: String { m.rates.flatMap { JSONLScanner.parseDate($0.date + "T12:00:00Z") }.map { text(Date(timeIntervalSince1970: Double($0) / 1000), .dateTime.month().day()) } ?? "" }
    // MARK: Accounts

    @ViewBuilder private var accounts: some View {
        account("claude.ai", L("Adds chats and Claude Code in the cloud, with the cost Claude itself reports."), settings.claude, .claude).modifier(Block())
        account("ChatGPT", L("Shows how much Codex you used on your other devices."), settings.chatGPT, .codex).modifier(Block())
        row(L("Antigravity plan limits"), L("Asks the running Antigravity app how much of your quota is left. To do that it reads the access token Antigravity keeps on this Mac. The token stays in memory and is only sent to Antigravity itself.")) {
            Toggle("", isOn: Binding(get: { settings.antigravityLimits }, set: { m.setAntigravityLimits($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.modifier(Block())
        Label(L("You sign in on the provider's own page, in a window of this app. The session stays on this Mac. Cookies from your browser are never read."), systemImage: "lock.fill").font(Theme.note).foregroundStyle(Theme.soft)
    }
    private func account(_ name: String, _ what: String, _ on: Bool, _ p: Provider) -> some View {
        row(name, what) {
            HStack(spacing: 8) {
                if on { Label(L("Signed in"), systemImage: "checkmark.circle.fill").font(Theme.note).foregroundStyle(Theme.soft).fixedSize() }
                if on { Button(L("Sign out")) { m.signOut(p) }.buttonStyle(LedgerButton()) } else { Button(L("Sign in")) { m.signIn(p) }.buttonStyle(LedgerButton(primary: true)) }
            }
        }
    }

    // MARK: Data

    @ViewBuilder private var data: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(L("Logs from other computers"), L("Copy .claude/projects or .codex/sessions from another computer and add the folder here. Nothing is counted twice.")) { Button(L("Add folder…")) { m.addFolder() }.buttonStyle(LedgerButton()) }
            ForEach(m.extraFolders, id: \.self) { f in HStack { Image(systemName: "folder"); Text(f).lineLimit(1).truncationMode(.middle); Spacer(); IconButton(symbol: "minus.circle", help: L("Remove")) { m.removeFolder(f) } }.font(Theme.note).foregroundStyle(Theme.soft) }
        }.modifier(Block())
        row(L("Export"), L("One line per day, source and model, in US dollars.")) { Button(L("Export CSV…")) { m.export() }.buttonStyle(LedgerButton()) }.modifier(Block())
        row(L("Storage"), L("Everything stays in one folder on this Mac.")) { Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Store.defaultURL]) }.buttonStyle(LedgerButton()) }.modifier(Block())
    }

    // MARK: Layout

    private var line: some View { Rectangle().fill(Theme.line).frame(height: 0.75) }
    private func row(_ t: String, _ note: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) { Text(t); if let note { Text(note).font(Theme.note).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true) } }
            Spacer(minLength: 0)
            control()
        }
    }
}

/// Several rows of settings on one tile
private struct Block: ViewModifier { func body(content: Content) -> some View { Tile(pad: 12) { VStack(alignment: .leading, spacing: 10) { content } } } }

struct AboutView: View {
    static let repository = URL(string: Bundle.main.object(forInfoDictionaryKey: "TLRepository") as? String ?? "")
    var body: some View {
        VStack(spacing: 12) {
            IconTile(size: 84).shadow(color: .black.opacity(0.12), radius: 5, y: 2).padding(.top, 14)
            Text("Token Ledger").font(.system(size: 20, weight: .semibold))
            Text(L("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")).font(Theme.note).foregroundStyle(Theme.soft)
            Text(L("What your AI subscriptions would cost at API prices.")).multilineTextAlignment(.center)
            if let r = Self.repository, r.scheme != nil { Link(L("Source code"), destination: r) }
            Text(L("Free and open source under the MIT License. An independent project, not affiliated with or endorsed by Anthropic, OpenAI or Google. All product names belong to their owners.")).font(Theme.note).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 380).padding(.top, 6)
        }.frame(maxWidth: .infinity)
    }
}
