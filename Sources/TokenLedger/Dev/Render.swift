import LedgerCore
import SwiftUI

/// Draws a view off screen into a PNG and quits. For screenshots and for checking layouts in every language.
///
///     TokenLedger --render=out.png [--view=panel|settings|accounts|data|about|share|card|welcome|icon] [--real]
///                 [--lang=de] [--region=DE] [--currency=EUR] [--card=dark] [--provider=Codex] [--period=all] [--dark]
///                 [--state=empty|prompts]
///
/// Uses made-up data unless --real is given.
@MainActor
enum Render {
    private static func arg(_ k: String) -> String? { CommandLine.arguments.first { $0.hasPrefix("--\(k)=") }.map { String($0.dropFirst(k.count + 3)) } }

    static func settings() -> Settings {
        L10n.region = arg("region").map { Locale.Region($0) }
        let s = Settings(nil); s.welcomed = true
        if let l = arg("lang").flatMap(Language.init) { s.language = l }
        if let c = arg("currency") { s.currency = c }
        s.darkCard = arg("card") == "dark"
        s.scope = arg("provider").flatMap(Provider.init); s.period = arg("period").flatMap(Period.init) ?? .month
        return s
    }
    static func demo() -> Model { let now = Demo.now; return Model(fixed: arg("state") == "empty" ? Snapshot() : Demo.snapshot(now: now), chats: Demo.chats, settings: settings(), rates: Demo.rates, now: now, prompts: arg("state") == "prompts") }

    static func run() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let real = CommandLine.arguments.contains("--real"), out = URL(fileURLWithPath: arg("render")!)
        let m = real ? (try? Store()).flatMap { s in (try? Report.build(s)).map { { x in let o = settings(); return Model(fixed: x, chats: (try? Report.topChats(s, x, from: o.period == .all ? 0 : Int(Summary(x, provider: nil, period: o.period).start.timeIntervalSince1970 * 1000), limit: 5)) ?? [], settings: o, rates: ExchangeRates.stored(s)) }($0) } } ?? demo() : demo()
        let v: AnyView
        switch arg("view") ?? "panel" {
        case "settings": v = AnyView(SettingsView())
        case "accounts": v = AnyView(SettingsView(tab: .accounts))
        case "data": v = AnyView(SettingsView(tab: .data))
        case "about": v = AnyView(SettingsView(tab: .about))
        case "share": v = AnyView(ShareView())
        case "card": v = AnyView(ShareCard())
        case "welcome": v = AnyView(WelcomeView())
        case "icon": v = AnyView(IconArt())
        default: v = AnyView(PanelView())
        }
        let host = NSHostingView(rootView: v.environmentObject(m).environmentObject(m.settings))
        let w = NSWindow(contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.backgroundColor = .clear; w.isOpaque = false; w.appearance = NSAppearance(named: CommandLine.arguments.contains("--dark") ? .darkAqua : .aqua); w.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)); host.layoutSubtreeIfNeeded()
        let size = host.bounds.size, scale = Double(arg("scale") ?? "2") ?? 2
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        r.size = size; host.cacheDisplay(in: host.bounds, to: r)
        do { try r.representation(using: .png, properties: [:])!.write(to: out); exit(0) } catch { print(error.localizedDescription); exit(1) }
    }
}

/// The app icon on the macOS grid: an 824 point tile on a 1024 point canvas. Built by scripts/make-icon.sh.
struct IconArt: View {
    var body: some View { IconTile(size: 824).shadow(color: .black.opacity(0.22), radius: 14, y: 10).frame(width: 1024, height: 1024) }
}
