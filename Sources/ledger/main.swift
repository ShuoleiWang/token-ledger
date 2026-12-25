import Foundation
import LedgerCore

// The same numbers as the app, in the terminal. See `ledger --help`.
let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") {
    print("""
    usage: ledger [--days=N | --all] [--daily] [--chats] [--codex-account] [--limits] [--db=PATH] [--add-root=FOLDER]

      --days=N          the last N days (default 30)
      --all             everything on record
      --daily           one line per day and source
      --chats           the most expensive chats (ids only)
      --codex-account   refresh the account-wide Codex totals first
      --limits          the weekly limit stretches behind the estimates
      --db=PATH         use another database
      --add-root=FOLDER also scan logs copied from another computer
    """)
    exit(0)
}
func opt(_ k: String) -> String? { args.first { $0.hasPrefix("--\(k)=") }.map { String($0.dropFirst(k.count + 3)) } }
let store = try Store(url: opt("db").map { URL(fileURLWithPath: $0) } ?? Store.defaultURL)
if let r = opt("add-root") { try JSONLScanner.setExtraRoots(Array(Set(JSONLScanner.extraRoots(store) + [r])), store) }
var t0 = Date()
func lap(_ n: String) { FileHandle.standardError.write(Data("\(n) \(String(format: "%.2f", Date().timeIntervalSince(t0)))s\n".utf8)); t0 = Date() }
try JSONLScanner.scan(into: store); lap("Claude Code logs")
try DesktopCache.ingest(into: store); lap("Claude desktop cache")
try CodexScanner.scan(into: store); lap("Codex logs")
try AntigravityScanner.scan(into: store); lap("Antigravity")
if args.contains("--codex-account") { try CodexAccount.refresh(store); lap("Codex account") }
let s = try Report.build(store); lap("Report")

let cal = Calendar.current, days = Int(opt("days") ?? "30") ?? 30
let from = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: Date()))!
let all = args.contains("--all"), fromMS = all ? 0 : Int(from.timeIntervalSince1970 * 1000)
func date(_ ms: Int) -> String { Date(timeIntervalSince1970: Double(ms) / 1000).formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
print("\(all ? "All time" : "Last \(days) days"), at API list prices (USD)")
for p in Provider.allCases {
    print(String(format: "%@  $%.2f", p.rawValue, Source.allCases.filter { $0.provider == p }.reduce(0) { $0 + s.total(from: fromMS, source: $1) }))
    for src in Source.allCases where src.provider == p {
        let c = s.total(from: fromMS, source: src), e = s.estimated(from: fromMS, source: src)
        if c > 0 { print(String(format: "  %@  $%.2f", src.title, c) + (e > 0 ? String(format: " ($%.2f estimated)", e) : "") + (all ? "  since " + (s.earliest { $0 == src }.map(date) ?? "-") : "")) }
    }
}
print(String(format: "Total  $%.2f", s.total(from: fromMS)))
let unpriced = s.unpricedModels + s.codex.unpriced + s.antigravityUnpriced
if !unpriced.isEmpty { print("No public price, not counted: \(unpriced.joined(separator: ", "))") }
if args.contains("--daily") {
    var d = from
    while d <= Date() {
        let n = cal.date(byAdding: .day, value: 1, to: d)!, a = Int(d.timeIntervalSince1970 * 1000), b = Int(n.timeIntervalSince1970 * 1000)
        print(String(format: "%02d/%02d", cal.component(.month, from: d), cal.component(.day, from: d)), Source.allCases.map { String(format: "%@ %.2f", $0.rawValue, s.total(from: a, to: b, source: $0)) }.joined(separator: "  "))
        d = n
    }
}
if args.contains("--limits") {
    if let r = s.rate { print(String(format: "1%% of the weekly Claude limit = $%.1f (Fable) / $%.1f (other models), +/- %.1f points, %d intervals", r.fable, r.other, r.error, r.samples)) }
    for e in s.epochs { print(date(e.start), "->", date(e.end), String(format: "week %.1f%%  code %.1f  chat %.1f", e.week, e.shareCode ?? 0, e.shareChat ?? 0)) }
}
if args.contains("--chats") { for c in try Report.topChats(store, s, from: fromMS, limit: 30) { print(c.id.prefix(8), String(format: "$%.2f", c.cost), c.exact ? "official" : "estimated") } }
