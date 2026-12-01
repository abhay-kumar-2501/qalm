import Foundation
import QalmCore

// The price table and its rows live in Core (`AutopilotPriceTable`, `autopilot.priceTable`), so
// the Settings pane edits exactly what the engine charges by.

extension Usage {
    static func + (lhs: Usage, rhs: Usage) -> Usage {
        Usage(inputTokens: lhs.inputTokens + rhs.inputTokens,
              outputTokens: lhs.outputTokens + rhs.outputTokens,
              cacheReadInputTokens: lhs.cacheReadInputTokens + rhs.cacheReadInputTokens,
              cacheCreationInputTokens: lhs.cacheCreationInputTokens + rhs.cacheCreationInputTokens)
    }
}
