import LedgerCore
import SwiftUI

extension Period {
    var short: String { switch self { case .today: L("Today"); case .week: L("7 days"); case .month: L("30 days"); case .all: L("All time") } }
    var title: String { switch self { case .today: L("Today"); case .week: L("Last 7 days"); case .month: L("Last 30 days"); case .all: L("All time") } }
}

extension Source {
    var name: String {
        switch self {
        case .code: "Claude Code"; case .cloud: L("Claude Code in the cloud"); case .cowork: "Claude Cowork"; case .antigravity: "Antigravity"
        case .chat: "Claude · " + L("Chat"); case .device: "Claude · " + L("Other computers"); case .other: "Claude · " + L("Other devices")
        case .codex: "Codex · " + L("This Mac"); case .codexOther: "Codex · " + L("Other devices")
        }
    }
    /// Where the number comes from
    var origin: String {
        switch self {
        case .code, .cowork, .codex, .antigravity: L("Real token counts from the logs on this Mac, at list price.")
        case .device: L("Real token counts from log folders you copied from other computers.")
        case .cloud: L("The list-price cost that Claude reports for each cloud session.")
        case .chat: L("The list-price cost that Claude reports for each chat. A reply that is still running is added up call by call and marked as estimated until Claude reports it. Older chats are estimated from their text.")
        case .other: L("Estimated: the account's weekly limit minus what this Mac, the cloud and chats explain.")
        case .codexOther: L("The account's usage minus this Mac. Days with official daily percentages are within about 10%; the rest is estimated and can be off by a third. The long-context surcharge is not included.")
        }
    }
}

/// The whole story on one page: the total over time, every source, the models, the chats and the plan limits.
struct Overview: View {
    @EnvironmentObject private var m: Model
    @EnvironmentObject private var settings: Settings

    var body: some View {
        let s = m.summary
        VStack(spacing: 8) {
            Tile {
                VStack(alignment: .leading, spacing: 0) {
                    Text(period).font(.system(size: 12)).foregroundStyle(Theme.soft).lineLimit(1)
                    Amount(usd: s.total, size: 32).frame(height: 40, alignment: .leading)
                    Text(caption).font(Theme.note).foregroundStyle(Theme.faint).lineLimit(1).minimumScaleFactor(0.75).frame(height: 14)
                    SpendingChart().padding(.top, 14)
                    Pills(items: Period.allCases.map { ($0, $0.short) }, selected: settings.period, fill: true) { m.show($0) }.padding(.top, 10)
                }
            }
            if !s.sources.isEmpty { Tile(pad: 10) { VStack(alignment: .leading, spacing: 0) { sources; notes }.padding(.horizontal, 4) } }
            if !s.models.isEmpty { list(L("By model"), s.models.prefix(5).map { ($0.name, $0.name.isEmpty ? L("Unknown model") : $0.name, $0.cost) }) }
            if settings.scope == nil || settings.scope == .claude, !m.chats.isEmpty { list(L("Most expensive chats"), m.chats.map { ($0.id, $0.title.isEmpty ? L("Untitled") : $0.title, $0.cost) }) }
            if !m.limits.isEmpty { Tile(pad: 10) { Limits().padding(.horizontal, 4) } }
        }
    }

    private var period: String {
        settings.period == .all ? L("Since %@", text(m.summary.sources.values.map(\.first).min().map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date(), .dateTime.year().month().day())) : settings.period.title
    }
    private var caption: String {
        let s = m.summary, base = Money.code == "USD" ? L("At API list prices") : L("At API list prices, in %@", Money.code)
        return s.estimated >= 0.01 * max(1, s.total) ? base + " · " + L("%@ of it estimated", Money.text(s.estimated)) : base
    }

    private var sources: some View {
        ForEach(Source.stack.filter { m.summary.sources[$0] != nil }, id: \.self) { x in
            let slice = m.summary.sources[x]!, day = Date(timeIntervalSince1970: Double(slice.first) / 1000)
            let since = settings.period == .all ? text(day, .dateTime.year().month(.defaultDigits).day()) : nil
            HStack(spacing: 7) {
                Circle().fill(x.color).frame(width: 8, height: 8)
                // Long translations give up the word before the date first, then the date
                ViewThatFits(in: .horizontal) {
                    label(x, slice, since.map { L("Since %@", $0) }); label(x, slice, since); label(x, slice, nil); Text(x.name).truncationMode(.tail)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(Money.exact(slice.cost)).fontWeight(.medium).fixedSize()
            }
            .font(.system(size: 12.5)).lineLimit(1).monospacedDigit().frame(height: 22).contentShape(.rect).help(x.origin).accessibilityElement(children: .combine)
        }
    }
    private func label(_ x: Source, _ s: Summary.Slice, _ since: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(x.name)
            // An amount only where part of it is measured
            if s.estimated >= 0.005 { Text(s.estimated > 0.995 * s.cost ? L("estimated") : L("%@ estimated", Money.text(s.estimated))).font(.system(size: 10)).foregroundStyle(Theme.soft).padding(.horizontal, 5).padding(.vertical, 1).background(Theme.track, in: .capsule) }
            if let since { Text(since).font(.system(size: 10.5)).foregroundStyle(Theme.faint) }
        }.fixedSize()
    }

    /// What the numbers above leave out
    @ViewBuilder private var notes: some View {
        let floor = settings.scope == nil || settings.scope == .claude ? m.unseen : nil
        if floor != nil || !m.unpriced.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let f = floor { Text(f > 0.25 * m.summary.cost(.claude) ? L("Claude on other computers: the limits cannot tell for this period, because too much of it was in chats and in the cloud.") : L("Claude on other computers: the limits show no sign of it. Less than about %@ would go unnoticed.", Money.text(f))) }
                if !m.unpriced.isEmpty { Text(L("No public price, so not counted: %@", m.unpriced.joined(separator: ", "))) }
            }
            .font(Theme.note).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 1)
        }
    }

    private func list(_ title: String, _ rows: [(id: String, name: String, cost: Double)]) -> some View {
        Tile(pad: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Heading(title)
                VStack(spacing: 0) {
                    ForEach(rows, id: \.id) { r in
                        HStack(spacing: 10) { Text(r.name).lineLimit(1).truncationMode(.tail); Spacer(minLength: 0); Text(Money.exact(r.cost)).fontWeight(.medium).monospacedDigit().fixedSize() }.font(.system(size: 12.5)).frame(height: 20)
                    }
                }
            }.padding(.horizontal, 4)
        }
    }
}
