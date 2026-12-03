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
    /// The cloud ignores hints (PRD 4.2): the request goes out exactly as the engine built it.
    public func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn {
        try await turn(request)
    }
}

extension RoutedAutopilotModel: ModelIdentifying {
    /// The Claude model a purpose would use, for the engine's existing per-purpose pricing. Never
    /// a local id: per-purpose state races when two turns of one purpose overlap, so the $0 path
    /// is per turn instead (`modelID(of:)`). Until the engine prices by turn, a local turn is
    /// over-charged at the cloud's rate, never a cloud turn under-charged.
    public func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String {
        if let identifying = cloud as? any ModelIdentifying { return identifying.modelID(for: purpose, escalated: escalated) }
        return LiveAutopilotModel.defaultModel(for: purpose, escalated: escalated).rawValue
    }

    /// The model id to price one routed turn by: the local provider's id (which
    /// `AutopilotPriceTable.chargedCost` charges $0), else the Claude model that served it.
    public func modelID(of routed: RoutedModelTurn) -> String {
        routed.isLocal ? routed.provider.rawValue : modelID(for: routed.purpose, escalated: routed.escalated)
    }
}
