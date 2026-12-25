import Foundation

/// Token usage of one request. The fields match `usage` in the Messages API.
public struct TokenUsage: Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var webSearches = 0
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, webSearches: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h; self.webSearches = webSearches
    }
    public var promptTokens: Int { input + cacheRead + cacheWrite5m + cacheWrite1h }
    public var total: Int { promptTokens + output }
}

/// US dollars per million tokens. Source: platform.claude.com/docs/en/about-claude/pricing, read on 2026-12-24.
public struct ModelPrice: Sendable {
    public let input, output, cacheRead: Double
    /// A 5-minute cache write costs 1.25x the input price, a 1-hour write 2x, for every model.
    var write5m: Double { input * 1.25 }
    var write1h: Double { input * 2 }
}

public enum Pricing {
    /// Bump this whenever the table changes: stored costs are then recomputed.
    public static let version = 1
    static let webSearch = 0.01

    static let table: [String: ModelPrice] = [
        "claude-fable-5-2": .init(input: 8, output: 40, cacheRead: 0.20),
        "claude-mythos-5-2": .init(input: 8, output: 40, cacheRead: 0.20),
        "claude-fable-5-1": .init(input: 10, output: 50, cacheRead: 0.25),
        "claude-mythos-5-1": .init(input: 10, output: 50, cacheRead: 0.25),
        "claude-fable-5": .init(input: 10, output: 50, cacheRead: 1),
        "claude-mythos-5": .init(input: 10, output: 50, cacheRead: 1),
        "claude-opus-5-6": .init(input: 4, output: 20, cacheRead: 0.20),
        "claude-opus-5-5": .init(input: 4, output: 20, cacheRead: 0.20),
        "claude-opus-5": .init(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-8": .init(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-7": .init(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-6": .init(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-5": .init(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-1": .init(input: 15, output: 75, cacheRead: 1.50),
        "claude-opus-4": .init(input: 15, output: 75, cacheRead: 1.50),
        "claude-sonnet-5-6": .init(input: 2, output: 10, cacheRead: 0.10),
        "claude-sonnet-5-5": .init(input: 2, output: 10, cacheRead: 0.10),
        "claude-sonnet-5": .init(input: 2, output: 10, cacheRead: 0.20),
        "claude-sonnet-4-6": .init(input: 3, output: 15, cacheRead: 0.30),
        "claude-sonnet-4-5": .init(input: 3, output: 15, cacheRead: 0.30),
        "claude-sonnet-4": .init(input: 3, output: 15, cacheRead: 0.30),
        "claude-haiku-4-5": .init(input: 1, output: 5, cacheRead: 0.10),
    ]
    /// Haiku 5.5 has two price tiers by prompt length, split at 100k tokens.
    static let haiku55Short = ModelPrice(input: 0.10, output: 0.50, cacheRead: 0.01)
    static let haiku55Long = ModelPrice(input: 0.50, output: 2.50, cacheRead: 0.05)

    /// "claude-opus-5-5-20260901[1m]" → "claude-opus-5-5"
    public static func normalize(_ raw: String) -> String {
        var m = raw.lowercased()
        if let i = m.firstIndex(of: "[") { m = String(m[..<i]) }
        if let i = m.lastIndex(of: "/") { m = String(m[m.index(after: i)...]) }
        if let r = m.range(of: #"[-@]\d{8}$"#, options: .regularExpression) { m.removeSubrange(r) }
        return m
    }

    /// Returns nil for a model without a known price. The app lists those instead of counting them as free.
    public static func cost(model: String, usage u: TokenUsage, fast: Bool = false, usOnly: Bool = false) -> Double? {
        let name = normalize(model)
        let p: ModelPrice
        if name == "claude-haiku-5-5" { p = u.promptTokens > 100_000 ? haiku55Long : haiku55Short }
        else if let t = table[name] { p = t }
        else { return nil }
        var c = Double(u.input) * p.input + Double(u.output) * p.output + Double(u.cacheRead) * p.cacheRead
        c += Double(u.cacheWrite5m) * p.write5m + Double(u.cacheWrite1h) * p.write1h
        c /= 1_000_000
        if fast { c *= 2 }
        if usOnly { c *= 1.1 }
        return c + Double(u.webSearches) * webSearch
    }

    public static func displayName(_ model: String) -> String {
        if model.hasPrefix("gpt-") {
            let p = model.dropFirst(4).split(separator: "-").map(String.init)
            return "GPT-" + ([p[0]] + p.dropFirst().map(\.capitalized)).joined(separator: " ")
        }
        if model.hasPrefix("gemini-") { return model.split(separator: "-").map { $0.capitalized }.joined(separator: " ") }
        var parts = normalize(model).split(separator: "-").map(String.init)
        guard parts.first == "claude", parts.count >= 3 else { return model }
        parts.removeFirst()
        return parts[0].capitalized + " " + parts.dropFirst().joined(separator: ".")
    }
}
