import LedgerCore
import SwiftUI

@main
struct TokenLedgerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @MainActor init() { if CommandLine.arguments.contains(where: { $0.hasPrefix("--render=") }) { Render.run() } }       // never returns
    // The scene also brings the standard menu, without which copy and paste would not work in the sign-in windows
    var body: some Scene { SwiftUI.Settings { SettingsView().environmentObject(delegate.model).environmentObject(delegate.model.settings) } }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let model = CommandLine.arguments.contains("--demo") ? Render.demo() : Model()
    private(set) var status: StatusItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Windows.shared.model = model
        if CommandLine.arguments.contains("--probe") { Task { await Probe.run(); exit(0) }; return }
        status = StatusItem(model)
        // A menu bar icon is easy to miss, so say hello once
        if !model.settings.welcomed { Windows.shared.open(.welcome) }
    }
    /// Opening the app again, from Finder or Spotlight, shows the panel
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { if !hasVisibleWindows { status?.toggle() }; return false }
}

enum AppWindow: String { case settings, share, welcome }

/// Plain windows. A menu bar app has no window of its own to hang the system scenes on.
@MainActor
final class Windows: NSObject, NSWindowDelegate {
    static let shared = Windows()
    weak var model: Model?
    private var windows: [AppWindow: NSWindow] = [:]

    func open(_ k: AppWindow) {
        guard let model else { return }
        if windows[k] == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: Self.view(k).environmentObject(model).environmentObject(model.settings)))
            w.styleMask = [.titled, .closable, .fullSizeContentView]; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false; w.delegate = self; windows[k] = w
            w.layoutIfNeeded(); w.center()
        }
        windows[k]?.title = k == .settings ? L("Settings") : "Token Ledger"
        NSApp.activate(ignoringOtherApps: true); windows[k]?.makeKeyAndOrderFront(nil)
    }
    func close(_ k: AppWindow) { windows[k]?.close() }
    nonisolated func windowWillClose(_ n: Notification) { MainActor.assumeIsolated { windows = windows.filter { $0.value !== n.object as? NSWindow } } }

    @ViewBuilder static func view(_ k: AppWindow) -> some View { switch k { case .settings: SettingsView(); case .share: ShareView(); case .welcome: WelcomeView() } }
}
