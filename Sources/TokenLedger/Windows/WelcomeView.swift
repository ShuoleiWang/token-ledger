import LedgerCore
import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    var body: some View {
        VStack(spacing: 0) {
            IconTile(size: 68).shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            Text("Token Ledger").font(.system(size: 22, weight: .semibold)).padding(.top, 14)
            Text(L("What your AI subscriptions would cost at API prices.")).foregroundStyle(Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            Tile(pad: 18) {
                VStack(alignment: .leading, spacing: 16) {
                    point("menubar.arrow.up.rectangle", L("Lives in the menu bar"), L("Click the icon at the top of the screen whenever you want to know."))
                    point("doc.text.magnifyingglass", L("Reads the logs you already have"), L("Claude Code, Codex and Antigravity keep token counts on this Mac. Nothing to set up."))
                    point("lock.shield", L("Keeps everything on this Mac"), L("No account, no tracking. Signing in to providers is optional and adds chats and other devices."))
                }
            }.padding(.top, 24)
            HStack(spacing: 14) {
                Picker(L("Language"), selection: $settings.language) { ForEach(Language.allCases) { Text($0.name).tag($0) } }.fixedSize()
                Spacer()
                Button { settings.welcomed = true; Windows.shared.close(.welcome) } label: { Text(L("Get started")).frame(minWidth: 96) }.buttonStyle(LedgerButton(primary: true)).keyboardShortcut(.defaultAction)
            }.padding(.top, 18)
        }
        .padding(.horizontal, 24).padding(.top, 44).padding(.bottom, 22)
        .frame(width: 480).background(Theme.ground).foregroundStyle(Theme.ink).font(Theme.body).environment(\.locale, L10n.locale)
        .onDisappear { settings.welcomed = true }
    }
    private func point(_ symbol: String, _ t: String, _ d: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .light)).foregroundStyle(Theme.soft).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) { Text(t).fontWeight(.semibold); Text(d).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
