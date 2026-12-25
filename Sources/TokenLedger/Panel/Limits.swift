import LedgerCore
import SwiftUI

/// How full each plan is and when it starts over, one line per limit
struct Limits: View {
    @EnvironmentObject private var m: Model
    var body: some View {
        // One grid for all products, so that the bars line up whatever the words are
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 0) {
            ForEach(Array(m.limits.enumerated()), id: \.element.provider) { i, x in
                Heading(L("%@ limits", x.provider == .antigravity ? "Antigravity (Gemini)" : x.provider.rawValue)).padding(.top, i == 0 ? 0 : 10).padding(.bottom, 3)
                line(L("5 hours"), x.five, x.fiveReset); line(L("This week"), x.week, x.weekReset)
                if x.provider == .codex, let c = m.snapshot.codex.credits {
                    HStack { Text(L("Credits left")); Spacer(); Text(c.formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))).fontWeight(.medium).monospacedDigit() }
                        .frame(height: 20).help(L("Used once the weekly limit is reached. 25 credits equal 1 US dollar at list prices."))
                }
            }
        }.font(.system(size: 12.5))
    }
    @ViewBuilder private func line(_ t: String, _ v: Double?, _ r: Int?) -> some View {
        if let v {
            GridRow {
                Text(t).fixedSize()
                GeometryReader { g in Capsule().fill(Theme.track).overlay(alignment: .leading) { Capsule().fill(Self.tint(v)).frame(width: max(5, g.size.width * min(1, v / 100))) } }.frame(height: 5)
                Text(percent(v / 100, v < 99.95 ? 1 : 0)).fontWeight(.medium).foregroundStyle(v >= 80 ? Self.tint(v) : Theme.ink).fixedSize().gridColumnAlignment(.trailing)
                Text(reset(r)).font(Theme.note).foregroundStyle(Theme.faint).fixedSize().gridColumnAlignment(.trailing)
            }.monospacedDigit().frame(height: 20)
        }
    }
    static func tint(_ v: Double) -> Color { v >= 95 ? Theme.critical : v >= 80 ? Theme.warning : Theme.soft }
    private func reset(_ r: Int?) -> String {
        guard let r, Double(r) / 1000 > Date().timeIntervalSince1970 else { return "" }
        return L("Resets %@", text(Date(timeIntervalSince1970: Double(r) / 1000), .dateTime.month(.defaultDigits).day().hour().minute()))
    }
}
