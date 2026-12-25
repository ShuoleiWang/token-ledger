import AppKit
import SwiftUI

/// The icon in the menu bar and the panel below it.
///
/// Built by hand rather than with MenuBarExtra. That one works out the height of its window on its own: with a scroll view inside,
/// the panel was once 10 points tall on a real menu bar while every off-screen rendering looked right.
@MainActor
final class StatusItem: NSObject, NSWindowDelegate {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let panel: NSPanel = Panel(contentRect: .init(x: 0, y: 0, width: PanelView.width, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var monitors: [Any] = [], closed = Date.distantPast
    /// Where the panel hangs: the middle of the icon, just under the menu bar
    private var anchor = NSPoint.zero
    private let model: Model

    init(_ model: Model) {
        self.model = model; super.init()
        let image = NSImage(systemSymbolName: "dollarsign.gauge.chart.lefthalf.righthalf", accessibilityDescription: "Token Ledger")
        image?.isTemplate = true
        item.button?.image = image; item.button?.target = self; item.button?.action = #selector(toggle); item.button?.sendAction(on: .leftMouseDown)

        panel.level = .popUpMenu; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]; panel.animationBehavior = .utilityWindow; panel.delegate = self
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        panel.contentView = NSHostingView(rootView: PanelView(open: { [weak self] in self?.close(); Windows.shared.open($0) })
            .fixedSize().onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.fit($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.ground).clipShape(shape).overlay(shape.strokeBorder(Theme.line, lineWidth: 0.5))
            .environmentObject(model).environmentObject(model.settings))
    }

    @objc func toggle() {
        if panel.isVisible { return close() }
        // The click on the icon that takes the focus away has just closed the panel; do not open it again
        guard Date().timeIntervalSince(closed) > 0.25 else { return }
        // With several displays, the icon that was clicked tells which one is meant
        guard let bar = [NSApp.currentEvent?.window, item.button?.window].compactMap({ $0 }).first(where: { $0.className.contains("StatusBar") }) else { return }
        anchor = NSPoint(x: bar.frame.midX, y: bar.frame.minY - 5)
        model.room = anchor.y - (screen?.visibleFrame.minY ?? 0) - 8; panel.contentView?.layoutSubtreeIfNeeded(); fit(panel.frame.size)
        panel.makeKeyAndOrderFront(nil); item.button?.highlight(true)
        // Events only reach these handlers on the main thread
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in MainActor.assumeIsolated { self?.close() } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode == 53, e.window is Panel else { return e }        // Escape
            MainActor.assumeIsolated { self?.close() }; return nil
        }) { monitors.append(m) }
    }
    private func close() {
        guard panel.isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        panel.orderOut(nil); item.button?.highlight(false); closed = Date()
    }
    func windowDidResignKey(_ n: Notification) { close() }

    private var screen: NSScreen? { NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main }
    /// Follows the size of the content; the top edge stays under the menu bar and the panel stays on its display
    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let area = screen?.visibleFrame ?? .zero, x = min(max(anchor.x - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.y - size.height, width: size.width, height: size.height), display: true); panel.invalidateShadow()
    }
}
