import Foundation
import Synchronization

/// One climb up the ladder: a provider abstained and the purpose moved to a higher tier (PRD
/// 4.3: "a failed rung hands the task up with a structured record"). For the receipt.
public struct ModelClimb: Sendable, Equatable {
    public var purpose: AutopilotModelRequest.Purpose
    public var from: ModelProviderID
    public var to: ModelTier
    public var reason: String

    public init(purpose: AutopilotModelRequest.Purpose, from: ModelProviderID, to: ModelTier, reason: String) {
        self.purpose = purpose
        self.from = from
        self.to = to
        self.reason = reason
    }
}

/// An `AutopilotModel` that asks `ModelRoutingPolicy` which provider answers each request and
/// delegates to it (on-device agent PRD 4.2, contract r4).
///
/// Not wired into the engine yet: the engine still builds `LiveAutopilotModel` directly. Wiring
/// (the engine constructs this instead, per task, and charges through
/// `AutopilotPriceTable.chargedCost`) is a follow-up once the open engine pull requests merge.
///
/// One instance serves one task: the floor each purpose climbed to persists for the instance's
/// life (rungs only go up), and consent is per task. The context is read fresh for every
/// request, so a consent the user revokes mid-task stops the next cloud turn.
///
/// With no local provider the cloud gets each request exactly as the engine built it, so the
/// request JSON is byte-for-byte today's.
public final class RoutedAutopilotModel: AutopilotModel {
    public let cloud: (any AutopilotModelProvider)?
    /// Local providers that really run offline and carry a local id. Others passed to `init`
    /// are dropped, so a misdescribed provider is never routed as local nor charged $0; of two
    /// with the same id, the first is kept.
    public let locals: [any AutopilotModelProvider]
    public let policy: ModelRoutingPolicy
    private let context: @Sendable () -> ModelRoutingContext

    private struct State {
        var floors: [AutopilotModelRequest.Purpose: ModelTier] = [:]
        var lastServed: [AutopilotModelRequest.Purpose: ModelProviderID] = [:]
        var climbs: [ModelClimb] = []
    }

    private let state = Mutex(State())

    public init(cloud: (any AutopilotModelProvider)?, locals: [any AutopilotModelProvider] = [],
                policy: ModelRoutingPolicy = ModelRoutingPolicy(),
                context: @escaping @Sendable () -> ModelRoutingContext = { ModelRoutingContext() }) {
        self.cloud = cloud
        var seen = Set<ModelProviderID>()
        self.locals = locals.filter { $0.capabilities.offline && $0.id.isLocal && seen.insert($0.id).inserted }
        self.policy = policy
        self.context = context
    }

    /// The provider that most recently answered (or is answering) `purpose`, for pricing.
    public func lastServedProvider(for purpose: AutopilotModelRequest.Purpose) -> ModelProviderID? {
        state.withLock { $0.lastServed[purpose] }
    }

    /// Climbs so far, oldest first.
    public var climbs: [ModelClimb] { state.withLock { $0.climbs } }

    /// The tier `purpose` has climbed to in this task, if any.
    public func floor(for purpose: AutopilotModelRequest.Purpose) -> ModelTier? {
        state.withLock { $0.floors[purpose] }
    }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        try await turn(request, hints: nil)
    }

    /// Routes and answers one request. Throws `AutopilotProviderError.providerUnavailable` with
    /// the policy's refusal when nothing may answer; a local `needsLargerModel` climbs and
    /// routes again (each climb raises the floor, so this ends within the number of tiers).
    public func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn {
        let purpose = request.purpose
        for _ in 0...ModelTier.allCases.count {
            try Task.checkCancellation()
            let floor = [state.withLock { $0.floors[purpose] }, hints?.minimumTier].compactMap { $0 }.max()
            let input = ModelRoutingInput(purpose: purpose, escalated: request.escalated, minimumTier: floor,
                                          providers: await snapshots(), context: context())
            let id: ModelProviderID
            switch policy.route(input) {
            case .refused(let refusal): throw AutopilotProviderError.providerUnavailable(refusal)
            case .provider(let chosen): id = chosen
            }
            guard let provider = provider(id) else {
                // Unreachable: the policy only picks from the snapshots built from these lists.
                throw AutopilotProviderError.providerUnavailable(ModelRoutingRefusal(purpose: purpose, reason: .noProvider))
            }
            state.withLock { $0.lastServed[purpose] = id }
            do {
                return try await provider.turn(request, hints: hints)
            } catch AutopilotProviderError.needsLargerModel(let reason) {
                let tier = provider.capabilities.tier
                guard id != cloud?.id, let next = tier.next else { throw AutopilotProviderError.needsLargerModel(reason: reason) }
                state.withLock { s in
                    if (s.floors[purpose] ?? .small) < next { s.floors[purpose] = next }
                    s.climbs.append(ModelClimb(purpose: purpose, from: id, to: next, reason: reason))
                }
            }
        }
        throw AutopilotProviderError.providerUnavailable(ModelRoutingRefusal(purpose: purpose, reason: .noProvider))
    }

    private func provider(_ id: ModelProviderID) -> (any AutopilotModelProvider)? {
        if let cloud, cloud.id == id { return cloud }
        return locals.first { $0.id == id }
    }

    /// Every provider's capabilities and current availability. Probed per request, lazily (no
    /// probe at launch, PRD 8.1); locals first, in the order given.
    private func snapshots() async -> [ModelProviderSnapshot] {
        var result: [ModelProviderSnapshot] = []
        for local in locals {
            result.append(ModelProviderSnapshot(id: local.id, kind: .local, capabilities: local.capabilities,
                                                availability: await local.availability()))
        }
        if let cloud {
            result.append(ModelProviderSnapshot(id: cloud.id, kind: .cloud, capabilities: cloud.capabilities,
                                                availability: await cloud.availability()))
        }
        return result
    }
}
