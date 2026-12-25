import LedgerCore
import SwiftUI

func hex(_ h: UInt32, _ a: Double = 1) -> Color { Color(.sRGB, red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, opacity: a) }
private func pair(_ light: UInt32, _ dark: UInt32, _ la: Double = 1, _ da: Double = 1) -> Color {
    Color(nsColor: NSColor(name: nil) { NSColor($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(dark, da) : hex(light, la)) })
}

/// Quiet tiles on a grey ground, system type, no color of its own: the only colors belong to the data.
enum Theme {
    static let ground = pair(0xececee, 0x1c1c1e), tile = pair(0xffffff, 0x2c2c2e), raised = pair(0xffffff, 0x636366)
    /// `faint` is for small print on tiles; on the ground it would be too pale
    static let ink = pair(0x1d1d1f, 0xf5f5f7), soft = pair(0x6e6e73, 0xa1a1a6), faint = pair(0x7f7f85, 0x8a8a8f)
    static let line = pair(0x000000, 0xffffff, 0.09, 0.12), track = pair(0x000000, 0xffffff, 0.055, 0.09)
    /// Behind the white knob of a switch
    static let knob = pair(0x1d1d1f, 0x8a8a8f)
    /// Reserved for plan limits that are running out
    static let warning = pair(0xb45309, 0xf0a44b), critical = pair(0xc0322b, 0xf2736a)
    static let body = Font.system(size: 13), note = Font.system(size: 11)
}

extension Provider {
    var color: Color { switch self { case .claude: Source.code.color; case .codex: Source.codex.color; case .antigravity: Source.antigravity.color } }
}
extension Source {
    /// A color belongs to a source, never to a rank, and none of them is a company's own. Every pair that can meet in a chart
    /// stays apart for color-blind readers on both tiles; a provider wears the color of its main source.
    var color: Color {
        switch self {
        case .code: pair(0x4f6fd6, 0x6f8df0); case .cloud: pair(0x22a3b3, 0x1fb0b0); case .chat: pair(0x8a3fa0, 0xa84bb5); case .cowork: pair(0xcf7a3a, 0xd88648)
        case .codex: pair(0xcf6a96, 0xd6779f); case .antigravity: pair(0xb98f2a, 0xbf9530)
        case .device, .other, .codexOther: pair(0x5f5f64, 0x6e6e73)       // whatever ran somewhere else stays out of the color
        }
    }
    /// Bottom to top in a stacked bar
    static let stack: [Source] = [.code, .cloud, .chat, .cowork, .device, .other, .codex, .codexOther, .antigravity]
}

/// The one surface everything sits on
struct Tile<C: View>: View {
    var pad = 14.0
    @ViewBuilder var content: C
    var body: some View { content.padding(pad).frame(maxWidth: .infinity, alignment: .leading).background(Theme.tile, in: .rect(cornerRadius: 14, style: .continuous)) }
}

/// The heading of a tile
struct Heading: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.soft).lineLimit(1) }
}

/// The mark: a gauge whose dial is shared out between the three products. `size` is the side of its square.
struct Mark: View {
    var size: Double, needle = Theme.ink
    var body: some View {
        // The dial spans 240 degrees and is open at the bottom
        let cuts = [0, 0.52, 0.80, 1], gap = 0.022
        ZStack {
            ForEach(Array(Provider.allCases.enumerated()), id: \.offset) { i, p in
                Circle().trim(from: (cuts[i] + (i == 0 ? 0 : gap / 2)) * 2 / 3, to: (cuts[i + 1] - (i == 2 ? 0 : gap / 2)) * 2 / 3)
                    .stroke(p.color, lineWidth: size * 0.17).rotationEffect(.degrees(150))
            }
            .padding(size * 0.085)
            Capsule().fill(needle).frame(width: size * 0.09, height: size * 0.36).offset(y: -size * 0.14).rotationEffect(.degrees(38))
            Circle().fill(needle).frame(width: size * 0.17)
        }
        .frame(width: size, height: size).offset(y: size * 0.08).accessibilityHidden(true)
    }
}

/// The app icon without its margin: the mark on a white tile, the same in light and dark
struct IconTile: View {
    var size: Double
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2257, style: .continuous)
        shape.fill(LinearGradient(colors: [.white, hex(0xe9e9ed)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: max(0.5, size / 400)))
            .overlay(Mark(size: size * 0.66, needle: hex(0x1d1d1f)))
            .frame(width: size, height: size).environment(\.colorScheme, .light)
    }
}

/// The total, with the cents a step back. Long amounts step down in size until they fit.
struct Amount: View {
    var usd: Double, size: Double
    var body: some View { ViewThatFits(in: .horizontal) { ForEach([1, 0.86, 0.74, 0.64, 0.55, 0.47, 0.4], id: \.self) { figures(size * $0) } } }
    private func figures(_ size: Double) -> some View {
        var s = Money.full(usd)
        s.font = .system(size: size, weight: .semibold)
        for r in s.runs where r.numberPart == .fraction || r.numberSymbol == .decimalSeparator { s[r.range].foregroundColor = Theme.soft }
        return Text(s).monospacedDigit().lineLimit(1).fixedSize()
    }
}

/// A smaller amount that steps down the same way, for narrow tiles. Neighbors pass the widest of their texts as `fit` and so end up at one size.
struct Figure: View {
    var text: String, size: Double, fit: String?
    init(_ text: String, size: Double, fit: String? = nil) { self.text = text; self.size = size; self.fit = fit }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([1, 0.88, 0.78, 0.68], id: \.self) { k in
                Text(fit ?? text).hidden().overlay(alignment: .leading) { Text(text).fixedSize() }.font(.system(size: size * k, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
            }
        }
    }
}

/// Buttons in the app's own colors, so they look the same in every window
struct LedgerButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .medium)).lineLimit(1).padding(.horizontal, 13).padding(.vertical, 6)
            .foregroundStyle(primary ? Theme.ground : Theme.ink)
            .background(primary ? Theme.ink : Theme.track, in: .rect(cornerRadius: 8, style: .continuous))
            .opacity(!enabled ? 0.5 : c.isPressed ? 0.7 : 1).contentShape(.rect)
    }
}
