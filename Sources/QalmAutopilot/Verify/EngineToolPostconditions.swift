import Foundation
import QalmCore

// Post-conditions of the engine's own tier 2 tools (PRD 6.1). Only a value written into a field
// is code-readable afterwards; presses and menu items have no state to read, so the verifier
// judges those from a fresh AX snapshot.

extension AXSetValueTool {
    var supportedPostconditions: Set<String> { ["axValue"] }

    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        guard let raw = input["app"]?.stringValue, let node = input["node"]?.intValue,
              let text = input["text"]?.stringValue else { return nil }
        return .axValue(app: resolveApp(raw) ?? raw, selector: "node:\(node)", equals: text)
    }
}
