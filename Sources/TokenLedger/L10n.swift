import Foundation

/// Languages the app ships. To add one, see CONTRIBUTING.md.
enum Language: String, CaseIterable, Identifiable {
    case english = "en", german = "de", spanish = "es", french = "fr", italian = "it", portuguese = "pt-BR", russian = "ru", japanese = "ja", korean = "ko", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant"
    var id: String { rawValue }
    /// Each language in its own words, so people can find theirs
    var name: String {
        switch self {
        case .english: "English"; case .german: "Deutsch"; case .spanish: "Español"; case .french: "Français"; case .italian: "Italiano"; case .portuguese: "Português (Brasil)"
        case .russian: "Русский"; case .japanese: "日本語"; case .korean: "한국어"; case .simplifiedChinese: "简体中文"; case .traditionalChinese: "繁體中文"
        }
    }
    /// The best match for the languages set in macOS
    static var system: Language { Bundle.preferredLocalizations(from: allCases.map(\.rawValue), forPreferences: Locale.preferredLanguages).first.flatMap(Language.init) ?? .english }
}

/// The app can switch language while it runs, so it looks strings up itself instead of leaving that to the system.
/// Keys are the English text; a missing translation therefore falls back to English.
enum L10n {
    nonisolated(unsafe) private(set) static var bundle: Bundle?
    /// The app language with the region set in macOS: dates, separators and the 12- or 24-hour clock follow the region.
    nonisolated(unsafe) private(set) static var locale = Locale(identifier: "en")

    static func use(_ l: Language) {
        let dir = CommandLine.arguments.first { $0.hasPrefix("--strings=") }.map { URL(fileURLWithPath: String($0.dropFirst(10))) } ?? Bundle.main.resourceURL
        bundle = dir.flatMap { Bundle(url: $0.appendingPathComponent("\(l.rawValue).lproj")) }
        var c = Locale.Components(identifier: l.rawValue)
        c.region = region ?? Locale.current.region; c.hourCycle = region == nil ? Locale.current.hourCycle : nil; c.firstDayOfWeek = region == nil ? Locale.current.firstDayOfWeek : nil
        locale = Locale(components: c)
    }
    /// For screenshots: pretend to be somewhere else
    nonisolated(unsafe) static var region: Locale.Region?
}

func L(_ key: String, _ args: CVarArg...) -> String {
    let s = L10n.bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    return args.isEmpty ? s : String(format: s, locale: L10n.locale, arguments: args)
}

/// Amounts are kept in US dollars, because list prices are, and only converted for display.
enum Money {
    nonisolated(unsafe) static var code = "USD"
    nonisolated(unsafe) static var rate = 1.0

    /// Cents only below a thousand: enough detail for small amounts, calm columns for large ones
    static func text(_ usd: Double) -> String {
        let v = usd * rate, s = style
        return slim(v.formatted(abs(v) >= 1000 ? s.precision(.fractionLength(0)) : s))
    }
    /// To the cent at any size, for lists
    static func exact(_ usd: Double) -> String { slim((usd * rate).formatted(style)) }
    static func full(_ usd: Double) -> AttributedString {
        var s = (usd * rate).formatted(style.attributed)
        while let r = s.range(of: "\u{FFE5}") { s.replaceSubrange(r, with: AttributedString("¥", attributes: s[r].runs.first?.attributes ?? .init())) }
        return s
    }
    /// Axis labels: already converted, as short as possible
    static func axis(_ v: Double) -> String { slim(v.formatted(v >= 10_000 ? style.precision(.fractionLength(0...1)).notation(.compactName) : style.precision(.fractionLength(v < 1 && v > 0 ? 2 : 0)))) }
    /// Japanese formats use a full-width yen sign, which tears a hole into a line of figures
    private static func slim(_ s: String) -> String { s.replacingOccurrences(of: "\u{FFE5}", with: "¥") }
    private static var style: FloatingPointFormatStyle<Double>.Currency { .currency(code: code).presentation(.narrow).locale(L10n.locale) }

    static func name(_ code: String) -> String { L10n.locale.localizedString(forCurrencyCode: code)?.capitalizedFirst ?? code }
}

func compact(_ n: Int) -> String { n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(L10n.locale)) }
func percent(_ v: Double, _ digits: Int = 0) -> String { v.formatted(.percent.precision(.fractionLength(digits)).locale(L10n.locale)) }
func text(_ d: Date, _ f: Date.FormatStyle) -> String { d.formatted(f.locale(L10n.locale)) }

extension String { var capitalizedFirst: String { prefix(1).uppercased(with: L10n.locale) + dropFirst() } }
