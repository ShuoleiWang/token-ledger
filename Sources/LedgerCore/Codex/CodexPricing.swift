import Foundation

/// OpenAI API list prices, US dollars per million tokens.
/// Source: developers.openai.com/api/docs/pricing, read on 2026-12-24. The retired gpt-5.2-codex and gpt-5-codex come from their model pages.
public enum CodexPricing {
    public static let version = 1
    struct Price { let input, cached, output: Double; var long = true; var fast = 2.0 }
    /// Above this input size, cache included, the whole request costs the long-context rate: 2x for input, 1.5x for output.
    static let longContext = 272_000

    static let table: [String: Price] = [
        "gpt-6.3-astra": .init(input: 8, cached: 0.40, output: 40),
        "gpt-6.2-astra": .init(input: 8, cached: 0.40, output: 40),
        "gpt-6-astra": .init(input: 10, cached: 1, output: 50),
        "gpt-6.2-sol": .init(input: 2, cached: 0.10, output: 10),
        "gpt-6.1-sol": .init(input: 2, cached: 0.10, output: 10),
        "gpt-6-sol": .init(input: 2, cached: 0.20, output: 10),
        "gpt-6.1-terra": .init(input: 1, cached: 0.05, output: 5),
        "gpt-6-luna": .init(input: 0.10, cached: 0.01, output: 0.50),
        "gpt-5.6-sol": .init(input: 5, cached: 0.50, output: 30),
        "gpt-5.6-terra": .init(input: 2, cached: 0.20, output: 12),
        "gpt-5.6-luna": .init(input: 0.20, cached: 0.02, output: 1.20),
        "gpt-5.5": .init(input: 5, cached: 0.50, output: 30, fast: 2.5),
        "gpt-5.4": .init(input: 2.50, cached: 0.25, output: 15),
        "gpt-5.4-mini": .init(input: 0.75, cached: 0.075, output: 4.50, long: false),
        "gpt-5.3-codex": .init(input: 1.75, cached: 0.175, output: 14, long: false),
        "gpt-5.2": .init(input: 1.75, cached: 0.175, output: 14, long: false),
        "gpt-5.2-codex": .init(input: 1.75, cached: 0.175, output: 14, long: false),
        "gpt-5.1": .init(input: 1.25, cached: 0.125, output: 10, long: false),
        "gpt-5-codex": .init(input: 1.25, cached: 0.125, output: 10, long: false),
    ]

    /// `input` includes cached and cacheWrite. A (30-minute) cache write costs 1.25x the input price, only on the 5.6 and 6 series.
    /// Returns nil for models without a public price, such as codex-auto-review.
    public static func cost(model: String, input: Int, cached: Int, cacheWrite: Int, output: Int, tier: String?, longRates: Bool = true) -> Double? {
        guard let p = table[model] else { return nil }
        let long = longRates && p.long && input > longContext
        let write = model.hasPrefix("gpt-6") || model.hasPrefix("gpt-5.6") ? 1.25 : 1
        var inCost = Double(max(0, input - cached - cacheWrite)) * p.input
        inCost += Double(cached) * p.cached
        inCost += Double(cacheWrite) * p.input * write
        let c = (inCost * (long ? 2 : 1) + Double(output) * p.output * (long ? 1.5 : 1)) / 1_000_000
        return tier == "priority" || tier == "fast" ? c * p.fast : c
    }
}
