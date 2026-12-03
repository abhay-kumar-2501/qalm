import Foundation

// Which provider answers a model request (on-device agent PRD 4.2, 4.3; contract r4). A pure
// value: same input, same answer, no I/O, so every rule is table-tested.

/// "Where qalm thinks" (PRD OD2 settings).
public enum ModelLocationSetting: String, Sendable, Codable, CaseIterable {
    /// Only models on this Mac. Hard tasks get the honest refusal, never the cloud.
    case onThisMac
    /// Models on this Mac first; Claude for hard tasks, each time with the user's consent.
    case onThisMacOfferClaude
    /// Claude, as today.
    case claude
}

/// Whether a provider runs on this Mac or in the cloud. Set by whoever builds the snapshot (the
/// router knows which list a provider came from), not inferred from its id.
public enum ModelProviderKind: String, Sendable, Codable {
    case local, cloud
}

/// One provider as the policy sees it: what it is, what it can do, whether it can answer now.
public struct ModelProviderSnapshot: Sendable, Equatable {
    public var id: ModelProviderID
    public var kind: ModelProviderKind
    public var capabilities: ModelCapabilities
    public var availability: ModelAvailability

    public init(id: ModelProviderID, kind: ModelProviderKind, capabilities: ModelCapabilities,
                availability: ModelAvailability) {
        self.id = id
        self.kind = kind
        self.capabilities = capabilities
        self.availability = availability
    }

    /// A local provider counts only if it really runs offline: one that does not is ignored, so
    /// a misdescribed provider can never be routed as local.
    var isUsableLocal: Bool { kind == .local && capabilities.offline }
}

/// The user's choices and the task's state, read fresh for every request (so revoking consent
/// takes effect on the next turn).
public struct ModelRoutingContext: Sendable, Equatable {
    public var setting: ModelLocationSetting
    /// The egress gate's Offline only switch (PRD 4.10): nothing that is not offline answers.
    public var offlineOnly: Bool
    /// Whether an Anthropic API key is stored.
    public var keyPresent: Bool
    /// The user allowed this task to use Claude (PRD 4.3: per task, shown what would be sent).
    public var cloudConsent: Bool
    /// The engine will show a confirm line before any write, which lets the small tier act
    /// (PRD 4.3 rung 2).
    public var confirmBeforeWrite: Bool

    /// The defaults are today's behaviour: Claude, online, key assumed (a missing key surfaces
    /// from the cloud call as it does today), no consent needed on the Claude setting.
    public init(setting: ModelLocationSetting = .claude, offlineOnly: Bool = false, keyPresent: Bool = true,
                cloudConsent: Bool = false, confirmBeforeWrite: Bool = false) {
        self.setting = setting
        self.offlineOnly = offlineOnly
        self.keyPresent = keyPresent
        self.cloudConsent = cloudConsent
        self.confirmBeforeWrite = confirmBeforeWrite
    }
}

/// Everything one routing decision depends on.
public struct ModelRoutingInput: Sendable, Equatable {
    public var purpose: AutopilotModelRequest.Purpose
    /// The request asked for the purpose's stronger model (`AutopilotModelRequest.escalated`):
    /// on the local tier that means at least `main`.
    public var escalated: Bool
    /// The lowest tier allowed (from hints, or a climb earlier in the task). Rungs only go up.
    public var minimumTier: ModelTier?
    public var providers: [ModelProviderSnapshot]
    public var context: ModelRoutingContext

    public init(purpose: AutopilotModelRequest.Purpose, escalated: Bool = false, minimumTier: ModelTier? = nil,
                providers: [ModelProviderSnapshot], context: ModelRoutingContext) {
        self.purpose = purpose
        self.escalated = escalated
        self.minimumTier = minimumTier
        self.providers = providers
        self.context = context
    }
}

/// Why no provider may answer, with the words to show (PRD 4.3 "None" rung).
public struct ModelRoutingRefusal: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Nothing registered can do this.
        case noProvider
        /// Offline only is on and nothing on this Mac can do this.
        case offlineOnly
        /// The setting is On this Mac and nothing on this Mac can do this.
        case localOnly
        /// A model on this Mac could do it once downloaded.
        case needsDownload(provider: ModelProviderID, bytes: Int64)
        /// A model on this Mac could do it once set up.
        case needsSetup(provider: ModelProviderID, reason: String)
        /// The provider that would answer is unavailable.
        case unavailable(provider: ModelProviderID, reason: String)
        /// Claude would answer, but no API key is stored.
        case missingKey
        /// Claude would answer, but this task has no consent to use it. The engine asks, then
        /// routes again.
        case cloudConsentRequired
    }

    public var purpose: AutopilotModelRequest.Purpose
    public var reason: Reason

    public init(purpose: AutopilotModelRequest.Purpose, reason: Reason) {
        self.purpose = purpose
        self.reason = reason
    }

    /// Plain words for the user.
    public var message: String {
        switch reason {
        case .noProvider:
            "No model is set up for this. Add an Anthropic API key, or turn on a model on this Mac, in Settings."
        case .offlineOnly:
            "Offline only is on, and this needs a bigger model than this Mac has. Run it when you're online, or keep it queued."
        case .localOnly:
            "This needs a bigger model than this Mac has. To let Claude help with hard tasks, change Where qalm thinks in Settings."
        case .needsDownload(_, let bytes):
            "This needs the model on this Mac. Download it (\(Self.gigabytes(bytes))) in Settings."
        case .needsSetup(_, let reason):
            "The model on this Mac needs setting up first: \(reason)"
        case .unavailable(_, let reason):
            "The model for this isn't available right now: \(reason)"
        case .missingKey:
            "This needs Claude. Add an Anthropic API key in Settings."
        case .cloudConsentRequired:
            "This needs Claude. Allow qalm to send this task to Claude?"
        }
    }

    /// "2.1 GB": decimal gigabytes, one decimal, the same in every locale.
    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), Double(max(bytes, 0)) / 1_000_000_000)
    }
}

/// The policy's answer.
public enum ModelRoutingDecision: Sendable, Equatable {
    case provider(ModelProviderID)
    case refused(ModelRoutingRefusal)
}

/// Picks the provider for one request (PRD 4.2, 4.3).
///
/// Rules, in order:
/// 1. With no local provider enabled, or on the Claude setting, it is today's cloud path: the
///    cloud answers, with no consent step and no key check (a missing key surfaces from the call,
///    as today). Offline only still wins: it never picks a provider that is not offline.
/// 2. Otherwise the lowest ready local tier that serves the purpose answers, never below the
///    floor (`minimumTier`, and `main` for an escalated request): rungs only go up. Ties keep
///    the providers' order.
///    - `small` (Apple) serves classify, bind, read and verify; act only with a confirm line
///      before any write; never plan or induce.
///    - `main` serves act and read.
///    - `large` serves act, read and plan.
/// 3. If no local provider can, the cloud answers only on "On this Mac, and offer Claude", with
///    Offline only off, a ready cloud provider, a key, and this task's consent.
/// 4. Otherwise a typed refusal, most actionable reason first: consent to ask for, a download,
///    a setup step, an unavailable model, then why the cloud is out of reach.
public struct ModelRoutingPolicy: Sendable, Equatable {
    public init() {}

    /// Whether a local tier may serve a purpose (rule 2).
    public static func serves(_ tier: ModelTier, _ purpose: AutopilotModelRequest.Purpose,
                              confirmBeforeWrite: Bool) -> Bool {
        switch tier {
        case .small:
            switch purpose {
            case .classify, .bind, .read, .verify: return true
            case .act: return confirmBeforeWrite
            case .plan, .induce: return false
            }
        case .main:
            return purpose == .act || purpose == .read
        case .large:
            return purpose == .act || purpose == .read || purpose == .plan
        case .frontier:
            return true
        }
    }

    public func route(_ input: ModelRoutingInput) -> ModelRoutingDecision {
        let context = input.context
        let locals = input.providers.filter(\.isUsableLocal)
        let cloud = input.providers.first { $0.kind == .cloud }
        func refuse(_ reason: ModelRoutingRefusal.Reason) -> ModelRoutingDecision {
            .refused(ModelRoutingRefusal(purpose: input.purpose, reason: reason))
        }

        // Rule 1: today's cloud path.
        if locals.isEmpty || (context.setting == .claude && !context.offlineOnly) {
            if context.offlineOnly { return refuse(.offlineOnly) }
            guard let cloud else { return refuse(.noProvider) }
            if let reason = Self.notReady(cloud) { return refuse(reason) }
            return .provider(cloud.id)
        }

        // Rule 2: the lowest local tier that serves, at or above the floor.
        var floor = input.minimumTier ?? .small
        if input.escalated, floor < .main { floor = .main }
        let serving = locals.filter {
            $0.capabilities.tier >= floor
                && Self.serves($0.capabilities.tier, input.purpose, confirmBeforeWrite: context.confirmBeforeWrite)
        }
        let ready = serving.enumerated().filter { $0.element.availability.isReady }
        if let pick = ready.min(by: { ($0.element.capabilities.tier.rank, $0.offset) < ($1.element.capabilities.tier.rank, $1.offset) }) {
            return .provider(pick.element.id)
        }

        // Rule 3: the cloud, only when offered, online, ready, keyed and consented.
        let cloudOffered = context.setting == .onThisMacOfferClaude && !context.offlineOnly
        if cloudOffered, let cloud, cloud.availability.isReady, context.keyPresent {
            return context.cloudConsent ? .provider(cloud.id) : refuse(.cloudConsentRequired)
        }

        // Rule 4: say why, most actionable first.
        for local in serving {
            if case .needsDownload(let bytes) = local.availability { return refuse(.needsDownload(provider: local.id, bytes: bytes)) }
        }
        for local in serving {
            if case .needsSetup(let reason) = local.availability { return refuse(.needsSetup(provider: local.id, reason: reason)) }
        }
        for local in serving {
            if case .unavailable(let reason) = local.availability { return refuse(.unavailable(provider: local.id, reason: reason)) }
        }
        if context.offlineOnly { return refuse(.offlineOnly) }
        if context.setting == .onThisMac { return refuse(.localOnly) }
        guard let cloud else { return refuse(.noProvider) }
        if let reason = Self.notReady(cloud) { return refuse(reason) }
        return refuse(.missingKey)
    }

    /// The refusal for a provider that is not ready, or nil when it is.
    static func notReady(_ provider: ModelProviderSnapshot) -> ModelRoutingRefusal.Reason? {
        switch provider.availability {
        case .ready: nil
        case .needsDownload(let bytes): .needsDownload(provider: provider.id, bytes: bytes)
        case .needsSetup(let reason): .needsSetup(provider: provider.id, reason: reason)
        case .unavailable(let reason): .unavailable(provider: provider.id, reason: reason)
        }
    }
}
