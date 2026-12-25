import LedgerCore
import SwiftUI

/// The picture people post. It never contains chat titles, account names or folders.
struct ShareCard: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    static let size = CGSize(width: 480, height: 600)
    var body: some View {
        let s = m.summary, total = max(s.total, .leastNonzeroMagnitude), parts = parts, widest = parts.map { Money.text($0.cost) }.max { $0.count < $1.count }
        VStack(spacing: 12) {
            Tile(pad: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(settings.scope.map { L("My %@ usage at API prices", $0.rawValue) } ?? L("My AI subscriptions at API prices")).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 12)
                        Text(settings.period.title).fixedSize()
                    }.font(.system(size: 13)).foregroundStyle(Theme.soft)
                    Amount(usd: s.total, size: 64).frame(height: 78, alignment: .leading).padding(.top, 2)
                    HStack(spacing: 16) {
                        stat(L("Tokens"), compact(s.tokens)); stat(L("Daily average"), Money.text(s.total / s.days))
                        if let t = s.models.first(where: { !$0.name.isEmpty }) { stat(L("Top model"), t.name) }
                    }.lineLimit(1).minimumScaleFactor(0.75)
                    GeometryReader { g in SpendingChart(height: g.size.height - 17, simple: true) }.padding(.top, 24).allowsHitTesting(false)
                }
            }
            HStack(spacing: 12) {
                ForEach(parts, id: \.name) { p in
                    Tile(pad: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) { if let c = p.color { Circle().fill(c).frame(width: 8, height: 8) }; Text(p.name).font(.system(size: 13)).foregroundStyle(Theme.soft).lineLimit(1).minimumScaleFactor(0.75) }
                            Figure(Money.text(p.cost), size: 20, fit: widest).frame(height: 25, alignment: .leading)
                            Text(percent(p.cost / total)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Mark(size: 15).padding(.bottom, 2); Text("Token Ledger").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                Text(L("At public API list prices, not what was paid")).font(Theme.note).foregroundStyle(Theme.soft).lineLimit(1).minimumScaleFactor(0.75)
            }.padding(.horizontal, 6).padding(.top, 4)
        }
        .padding(24).frame(width: Self.size.width, height: Self.size.height).foregroundStyle(Theme.ink).background(Theme.ground)
        .environment(\.colorScheme, settings.darkCard ? .dark : .light).environment(\.locale, L10n.locale)
    }
    /// Everything splits by product, in the colors of the chart; one product by its three biggest models
    private var parts: [(name: String, cost: Double, color: Color?)] {
        let s = m.summary
        if settings.scope != nil { return s.models.filter { !$0.name.isEmpty }.prefix(3).map { ($0.name, $0.cost, nil) } }
        return Provider.allCases.filter { s.cost($0) > 0 }.map { ($0.rawValue, s.cost($0), $0.color) }
    }
    private func stat(_ t: String, _ v: String) -> some View { (Text(t + "  ").foregroundStyle(Theme.soft) + Text(v).fontWeight(.medium)).font(.system(size: 12)).monospacedDigit() }
}

struct ShareView: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    @State private var copied = false
    var body: some View {
        VStack(spacing: 16) {
            ShareCard().clipShape(.rect(cornerRadius: 22, style: .continuous)).scaleEffect(0.75).frame(width: ShareCard.size.width * 0.75, height: ShareCard.size.height * 0.75).shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            Pills(items: Period.allCases.map { ($0, $0.short) }, selected: settings.period, size: 12) { m.show($0) }
            Pills(items: [(false, L("Light")), (true, L("Dark"))], selected: settings.darkCard, size: 12) { settings.darkCard = $0 }
            HStack(spacing: 10) {
                Button { copy() } label: { Label(copied ? L("Copied") : L("Copy image"), systemImage: copied ? "checkmark" : "doc.on.doc").frame(minWidth: 118) }.buttonStyle(LedgerButton(primary: true))
                Button { save() } label: { Label(L("Save image…"), systemImage: "square.and.arrow.down").frame(minWidth: 118) }.buttonStyle(LedgerButton())
            }
        }
        .padding(.top, 44).padding([.horizontal, .bottom], 28).background(Theme.ground).foregroundStyle(Theme.ink)
    }
    private func png() -> Data? {
        let r = ImageRenderer(content: ShareCard().environmentObject(m).environmentObject(settings)); r.scale = 2.25        // 1080 x 1350, the common portrait size
        return r.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
    private func copy() {
        guard let d = png() else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setData(d, forType: .png)
        copied = true; Task { try? await Task.sleep(for: .seconds(1.6)); copied = false }
    }
    private func save() {
        let p = NSSavePanel(); p.nameFieldStringValue = "token-ledger.png"; p.allowedContentTypes = [.png]
        if p.runModal() == .OK, let u = p.url, let d = png() { do { try d.write(to: u) } catch { m.error = error.localizedDescription } }
    }
}
