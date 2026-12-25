import LedgerCore
import SwiftUI

/// Stacked bars, one color per source. The exact amounts appear on hover.
struct SpendingChart: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings
    @State private var hover: Int?
    var height = 88.0
    /// For the share card: one color per product when looking at everything, and no scale
    var simple = false

    private struct Part { var name: String, color: Color, cost: Double }
    private func parts(_ b: Summary.Bar) -> [Part] {
        simple && settings.scope == nil ? Provider.allCases.compactMap { p in let c = b.parts.reduce(0) { $1.key.provider == p ? $0 + $1.value : $0 }; return c > 0 ? Part(name: p.rawValue, color: p.color, cost: c) : nil }
            : Source.stack.compactMap { s in b.parts[s].map { Part(name: s.name, color: s.color, cost: $0) } }
    }

    var body: some View {
        let bars = m.summary.bars, most = max(bars.map(\.total).max() ?? 0, .leastNonzeroMagnitude), (lines, step) = simple ? (0, 0) : Self.scale(most * Money.rate), top = simple ? most : Double(lines) * step / Money.rate
        HStack(alignment: .top, spacing: 8) {
            if !simple, m.summary.total > 0 {
                ZStack(alignment: .bottomTrailing) { ForEach(0...lines, id: \.self) { i in Text(Money.axis(Double(i) * step)).offset(y: 6.5 - Double(i) * height / Double(lines)) } }
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.faint).fixedSize().frame(height: height, alignment: .bottomTrailing)
            }
            VStack(spacing: 5) {
                columns(bars, top).background(alignment: .bottom) { ForEach(0...lines, id: \.self) { i in Rectangle().fill(Theme.line).frame(height: 0.5).offset(y: 0.5 - Double(i) * height / Double(max(1, lines))) } }
                    .overlay { tracker(bars.count) }.overlay(alignment: .topLeading) { bubble(bars) }
                    .overlay { if m.summary.total <= 0 { Text(L("No usage in this period")).font(.system(size: 12)).foregroundStyle(Theme.faint) } }
                axis(bars)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(L("Spending") + ", " + settings.period.title + ", " + Money.text(m.summary.total))
    }
    /// Two or three round steps that end just above the highest bar
    private static func scale(_ most: Double) -> (Int, Double) {
        func round(_ v: Double) -> Double { let p = pow(10, floor(log10(v))); return ([1, 2, 3, 4, 5, 6, 8].first { $0 * p >= v * 0.9999 } ?? 10) * p }
        return [2, 3].map { ($0, round(most / Double($0))) }.min { Double($0.0) * $0.1 < Double($1.0) * $1.1 }!
    }

    private func columns(_ bars: [Summary.Bar], _ top: Double) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(bars.enumerated()), id: \.element.id) { i, b in
                let p = parts(b)
                VStack(spacing: 1) { ForEach(Array(p.enumerated().reversed()), id: \.offset) { _, x in Rectangle().fill(x.color).frame(height: max(0.75, height * x.cost / top - (p.count > 1 ? 1 : 0))) } }
                    .clipShape(.rect(cornerRadius: 1.5))
                    .frame(maxWidth: 22).padding(.horizontal, bars.count > 20 ? 1 : bars.count > 10 ? 2.5 : 6).frame(maxWidth: .infinity)
                    .opacity(hover == nil || hover == i ? 1 : 0.35)
            }
        }
        .frame(height: height, alignment: .bottom)
    }
    private func tracker(_ n: Int) -> some View {
        GeometryReader { g in
            Color.clear.contentShape(.rect).onContinuousHover {
                if case .active(let p) = $0, n > 0 { hover = min(n - 1, max(0, Int(p.x / g.size.width * Double(n)))) } else { hover = nil }
            }
        }
    }
    @ViewBuilder private func bubble(_ bars: [Summary.Bar]) -> some View {
        if let h = hover, bars.indices.contains(h), bars[h].total > 0 {
            GeometryReader { g in
                let x = g.size.width * (Double(h) + 0.5) / Double(bars.count), left = x > g.size.width / 2
                VStack(alignment: .leading, spacing: 3) {
                    HStack { Text(label(bars[h].date, long: true)).fontWeight(.semibold); Spacer(minLength: 14); Text(Money.text(bars[h].total)).fontWeight(.semibold) }
                    ForEach(Array(parts(bars[h]).reversed().enumerated()), id: \.offset) { _, p in HStack(spacing: 5) { Circle().fill(p.color).frame(width: 6, height: 6); Text(p.name); Spacer(minLength: 14); Text(Money.text(p.cost)) } }
                }
                .font(Theme.note).monospacedDigit().padding(8).fixedSize().background(Theme.raised, in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .frame(width: g.size.width, alignment: left ? .leading : .trailing)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Axis

    private func axis(_ bars: [Summary.Bar]) -> some View {
        GeometryReader { g in
            let w = g.size.width / Double(max(1, bars.count)), step = Self.stride(bars.count, settings.period)
            ForEach(Array(bars.indices.reversed().filter { (bars.count - 1 - $0) % step == 0 || settings.period == .today && $0 % 6 == 0 }.filter { settings.period != .today || $0 % 6 == 0 }), id: \.self) { i in
                Text(label(bars[i].date, long: false)).font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.faint).fixedSize()
                    .position(x: min(max((Double(i) + 0.5) * w, 14), g.size.width - 16), y: 6)
            }
        }
        .frame(height: 12)
    }
    private static func stride(_ n: Int, _ p: Period) -> Int { switch p { case .week, .today: 1; case .month: 7; case .all: max(1, Int((Double(n) / 7).rounded(.up))) } }
    private func label(_ d: Date, long: Bool) -> String {
        switch settings.period {
        case .today: text(d, .dateTime.hour())
        case .week: text(d, long ? .dateTime.weekday(.abbreviated).month(.abbreviated).day() : .dateTime.weekday(.abbreviated))
        case .month: text(d, long ? .dateTime.weekday(.abbreviated).month(.abbreviated).day() : .dateTime.month(.defaultDigits).day())
        case .all: text(d, long ? .dateTime.year().month(.wide) : .dateTime.month(.abbreviated))
        }
    }
}
