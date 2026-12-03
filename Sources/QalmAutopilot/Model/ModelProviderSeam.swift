import Foundation
import QalmCore

// The cloud side of the provider seam (on-device agent PRD 4.2, contract r4). Kept out of
// LiveAutopilotModel.swift so this change adds files only. Not used by the engine yet: wiring
// `RoutedAutopilotModel` into the engine is a follow-up.

/// Today's Claude path as a provider: frontier tier, always ready (a missing key still surfaces
/// from the call as `AutopilotModelError.api(.missingKey)`, exactly as today; the router gets
/// key presence separately), hints ignored, request untouched.
extension LiveAutopilotModel: AutopilotModelProvider {
    public var id: ModelProviderID { .anthropic }
    public var capabilities: ModelCapabilities { .anthropicFrontier }
    public func availability() async -> ModelAvailability { .ready }
    /// An estimate: counting through the API would be a network call per request.
    public func tokenCount(_ request: AutopilotModelRequest) async -> Int { ModelTokenEstimate.conservative(request) }
}

/// Pricing for a routed model: a purpose last served by a local provider is reported under that
/// provider's id (which `AutopilotPriceTable.chargedCost` charges $0); otherwise the cloud says
/// which Claude model served it, as today.
extension RoutedAutopilotModel: ModelIdentifying {
    func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String {
        if let served = lastServedProvider(for: purpose), served.isLocal { return served.rawValue }
        if let identifying = cloud as? any ModelIdentifying { return identifying.modelID(for: purpose, escalated: escalated) }
        return LiveAutopilotModel.defaultModel(for: purpose, escalated: escalated).rawValue
    }
}
