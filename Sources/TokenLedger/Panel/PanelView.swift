import LedgerCore
import SwiftUI

struct PanelView: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    var open: (AppWindow) -> Void = { _ in }
    static let width = 380.0
    @State private var content = 600.0

    var body: some View {
        VStack(spacing: 8) {
            header
            // As tall as its content. Only on a display too small for that does the middle part scroll
            ScrollView {
                VStack(spacing: 8) {
                    if m.snapshot.points.isEmpty { empty; if !m.limits.isEmpty { Tile(pad: 10) { Limits().padding(.horizontal, 4) } } } else { Overview() }
                    prompts
                }
                .onGeometryChange(for: Double.self, of: { $0.size.height }) { content = $0 }
            }
            // Always-on scroll bars would push the tiles aside. A soft edge says that there is more
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).frame(height: min(content, m.room - 84))
            .mask { VStack(spacing: 0) { Rectangle(); if content > m.room - 84 { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24) } } }
            footer
        }
        .padding(12).frame(width: Self.width).background(Theme.ground).foregroundStyle(Theme.ink).font(Theme.body)
        .environment(\.locale, L10n.locale)
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach([Provider?.none] + Provider.allCases, id: \.self) { p in
                let on = p == settings.scope
                Button { m.show(p) } label: { Text(p?.rawValue ?? L("All")).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1).padding(.horizontal, 6).frame(height: 22).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(on ? Theme.ink : Theme.soft).accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 4)
            IconButton(symbol: "arrow.clockwise", help: L("Refresh"), spinning: m.busy != nil) { m.refreshAll() }.disabled(m.busy != nil)
            IconButton(symbol: "square.and.arrow.up", help: L("Share card…")) { open(.share) }
            Menu {
                Button(L("Settings…")) { open(.settings) }
                Button(L("Share card…")) { open(.share) }
                Button(L("Export CSV…")) { NSApp.activate(ignoringOtherApps: true); m.export() }
                Divider()
                Button(L("Quit Token Ledger")) { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).font(.system(size: 12, weight: .medium)).frame(width: 24, height: 22).foregroundStyle(Theme.soft).accessibilityLabel(L("More"))
        }
        .padding(.bottom, 2).padding(.horizontal, 8)
    }

    private var empty: some View {
        Tile {
            VStack(spacing: 6) {
                Mark(size: 40).padding(.bottom, 10)
                Text(m.busy == nil ? L("Nothing on the books yet") : L("Opening the books…")).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
                Text(m.busy ?? L("Use Claude Code, Codex or Antigravity on this Mac and your usage appears here by itself.")).font(.system(size: 12)).foregroundStyle(Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14).padding(.vertical, 40).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var prompts: some View {
        if m.showsPrompts {
            if settings.scope != .codex, settings.scope != .antigravity, !settings.claude { Prompt(id: "claude", text: L("Sign in to %@ to include chats and cloud sessions", "claude.ai")) { m.signIn(.claude) } }
            if settings.scope != .claude, settings.scope != .antigravity, !settings.chatGPT, m.snapshot.points.contains(where: { $0.source == .codex }) { Prompt(id: "chatgpt", text: L("Sign in to %@ to count Codex on your other devices", "ChatGPT")) { m.signIn(.codex) } }
        }
        if let e = m.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(Theme.note).foregroundStyle(Theme.warning).padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private var footer: some View {
        HStack(spacing: 5) {
            if let b = m.busy { Text(b).lineLimit(1) } else if let u = m.updated { Text(L("Updated %@", text(u, .dateTime.hour().minute()))) }
            Spacer()
        }
        .font(Theme.note).foregroundStyle(Theme.soft).monospacedDigit().padding(.horizontal, 14).padding(.top, 2)
    }
}

// MARK: Building blocks

struct IconButton: View {
    var symbol: String, help: String, spinning = false, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 24, height: 22)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: spinning)
                .background(hover ? Theme.track : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.soft).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

/// A row of choices where the selected one sits on a sliding pill. With `fill` the choices share the width evenly.
struct Pills<T: Hashable>: View {
    var items: [(T, String)], selected: T, size = 11.5, fill = false, pick: (T) -> Void
    @Namespace private var pill
    // Labels keep their size as long as the row fits; only a long translation makes them shrink
    var body: some View { ViewThatFits(in: .horizontal) { row(shrink: 1).fixedSize(horizontal: !fill, vertical: true); row(shrink: 0.7) } }
    private func row(shrink: Double) -> some View {
        HStack(spacing: 1) {
            ForEach(items, id: \.0) { v, name in
                Button { pick(v) } label: {
                    Text(name).font(.system(size: size, weight: v == selected ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(shrink).fixedSize(horizontal: shrink == 1, vertical: false)
                        .padding(.horizontal, 8).frame(maxWidth: fill ? .infinity : nil).frame(height: 22)
                        .background { if v == selected { RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Theme.raised).shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5).matchedGeometryEffect(id: "pill", in: pill) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(v == selected ? Theme.ink : Theme.soft).accessibilityAddTraits(v == selected ? .isSelected : [])
            }
        }
        .padding(2).background(Theme.track, in: .rect(cornerRadius: 7.5, style: .continuous))
    }
}

struct Prompt: View {
    @EnvironmentObject private var settings: Settings
    var id: String, text: String, action: () -> Void
    var body: some View {
        if !settings.hidden.contains(id) {
            Tile(pad: 0) {
                HStack(spacing: 6) {
                    Button(action: action) {
                        HStack(spacing: 8) {
                            Image(systemName: "person.crop.circle.badge.plus").foregroundStyle(Theme.soft)
                            Text(text).font(.system(size: 12)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                    IconButton(symbol: "xmark", help: L("Hide")) { withAnimation { _ = settings.hidden.insert(id) } }
                }
                .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 8)
            }
        }
    }
}
