import Foundation
import QalmCore

/// US dollars per million tokens for one model (10A.4 budgets: "a price table in settings").
///
/// Values come from the `claude-api` skill's model table (cached 2026-11-03) and its prompt
/// caching economics: cache writes at 1.25x input for the 5-minute TTL (the only TTL qalm uses),
/// cache reads at the model's published read price. They are defaults; the table lives in the
/// settings so a price change needs no release.
public struct ModelPrice: Codable, Sendable, Equatable {
    public var inputPerMTok: Double
    public var outputPerMTok: Double
    public var cacheWritePerMTok: Double
    public var cacheReadPerMTok: Double
    /// Prompts above `longContextThreshold` input tokens bill at these rates instead (Haiku 5.5:
    /// $0.50 / $2.50 above 100K). Nil when the model has one rate.
    public var longContextThreshold: Int?
    public var longInputPerMTok: Double?
    public var longOutputPerMTok: Double?

    public init(inputPerMTok: Double, outputPerMTok: Double, cacheWritePerMTok: Double, cacheReadPerMTok: Double,
                longContextThreshold: Int? = nil, longInputPerMTok: Double? = nil, longOutputPerMTok: Double? = nil) {
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
        self.cacheWritePerMTok = cacheWritePerMTok
        self.cacheReadPerMTok = cacheReadPerMTok
        self.longContextThreshold = longContextThreshold
        self.longInputPerMTok = longInputPerMTok
        self.longOutputPerMTok = longOutputPerMTok
    }

    /// Cost of one response's `usage` in US dollars.
    public func cost(of usage: Usage) -> Double {
        let promptTokens = usage.inputTokens + usage.cacheReadInputTokens + usage.cacheCreationInputTokens
        var input = inputPerMTok, output = outputPerMTok, write = cacheWritePerMTok, read = cacheReadPerMTok
        if let threshold = longContextThreshold, promptTokens > threshold,
           let longIn = longInputPerMTok, let longOut = longOutputPerMTok {
            // Scale the cache rates with the input rate so their ratio to input holds.
            let factor = inputPerMTok > 0 ? longIn / inputPerMTok : 1
            input = longIn
            output = longOut
            write *= factor
            read *= factor
        }
        let dollars = Double(usage.inputTokens) * input
            + Double(usage.outputTokens) * output
            + Double(usage.cacheCreationInputTokens) * write
            + Double(usage.cacheReadInputTokens) * read
        return dollars / 1_000_000
    }
}

/// The price table, keyed by model ID.
public struct PriceTable: Codable, Sendable, Equatable {
    public var prices: [String: ModelPrice]

    public init(prices: [String: ModelPrice]) { self.prices = prices }

    /// From the `claude-api` skill: Opus 5.5 $4 / $20, cache reads $0.20; Haiku 5.5 $0.10 / $0.50
    /// up to 100K prompt tokens and $0.50 / $2.50 above. Cache writes 1.25x input (5-minute TTL).
    /// Haiku's cache read is the generic 0.1x of input (the skill quotes no Haiku-specific value).
    public static let defaults = PriceTable(prices: [
        ClaudeModel.opus.rawValue: ModelPrice(inputPerMTok: 4.00, outputPerMTok: 20.00,
                                              cacheWritePerMTok: 5.00, cacheReadPerMTok: 0.20),
        ClaudeModel.haiku.rawValue: ModelPrice(inputPerMTok: 0.10, outputPerMTok: 0.50,
                                               cacheWritePerMTok: 0.125, cacheReadPerMTok: 0.01,
                                               longContextThreshold: 100_000,
                                               longInputPerMTok: 0.50, longOutputPerMTok: 2.50),
    ])

    /// Cost of `usage` for `model`. An unknown model is priced as the default model, so a missing
    /// row never makes a task look free.
    public func cost(of usage: Usage, model: String) -> Double {
        let price = prices[model] ?? prices[ClaudeModel.opus.rawValue] ?? Self.defaults.prices[ClaudeModel.opus.rawValue]!
        return price.cost(of: usage)
    }
}

extension Usage {
    static func + (lhs: Usage, rhs: Usage) -> Usage {
        Usage(inputTokens: lhs.inputTokens + rhs.inputTokens,
              outputTokens: lhs.outputTokens + rhs.outputTokens,
              cacheReadInputTokens: lhs.cacheReadInputTokens + rhs.cacheReadInputTokens,
              cacheCreationInputTokens: lhs.cacheCreationInputTokens + rhs.cacheCreationInputTokens)
    }
}
