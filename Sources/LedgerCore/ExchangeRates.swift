import Foundation

/// Daily reference rates of the European Central Bank. List prices are in US dollars; this only changes how they are shown.
/// Fetched only while the user has picked another currency. The request carries nothing about the user or the usage.
public struct ExchangeRates: Codable, Equatable, Sendable {
    public var date: String
    /// Units per euro
    public var perEuro: [String: Double]

    public init(date: String, perEuro: [String: Double]) { self.date = date; self.perEuro = perEuro }

    static let source = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    public var currencies: [String] { (perEuro.keys + ["EUR"]).sorted() }
    /// How much one US dollar is worth, or nil for a currency the bank does not list.
    public func perDollar(_ code: String) -> Double? {
        if code == "USD" { return 1 }
        guard let usd = perEuro["USD"], usd > 0 else { return nil }
        return code == "EUR" ? 1 / usd : perEuro[code].map { $0 / usd }
    }

    static func parse(_ xml: String) -> ExchangeRates? {
        func all(_ p: String) -> [[String]] {
            let r = try! NSRegularExpression(pattern: p), n = xml as NSString
            return r.matches(in: xml, range: NSRange(location: 0, length: n.length)).map { m in (1..<m.numberOfRanges).map { n.substring(with: m.range(at: $0)) } }
        }
        guard let day = all(#"time=['"](\d{4}-\d{2}-\d{2})['"]"#).first?.first else { return nil }
        let rates = all(#"currency=['"]([A-Z]{3})['"]\s+rate=['"]([0-9.]+)['"]"#).reduce(into: [String: Double]()) { $0[$1[0]] = Double($1[1]) }
        return rates["USD"] == nil ? nil : .init(date: day, perEuro: rates)
    }

    public static func stored(_ store: Store) -> ExchangeRates? {
        (try? store.meta("exchange_rates")).flatMap { $0 }.flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) }
    }
    public static func refresh(_ store: Store) async throws -> ExchangeRates {
        let session = URLSession(configuration: .ephemeral); defer { session.finishTasksAndInvalidate() }
        let (data, _) = try await session.data(for: URLRequest(url: source, timeoutInterval: 20))
        guard let r = parse(String(decoding: data, as: UTF8.self)) else { throw LedgerError("the exchange rate file has an unknown format") }
        try store.setMeta("exchange_rates", String(decoding: JSONEncoder().encode(r), as: UTF8.self))
        return r
    }
}
