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

    /// Whether nothing it is given leaves the Mac. An external runtime never counts, whatever
    /// it says about itself (someone else's process, PRD 7.6).
    public var isOffline: Bool { capabilities.offline && !id.isExternal }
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
    /// Development only (owner decision, PRD 7.6): lets `external.` runtimes answer on a local
    /// setting. Off by default; never under Offline only.
    public var allowExternalRuntimes: Bool

    /// The defaults are today's behaviour: Claude, online, key assumed (a missing key surfaces
    /// from the cloud call as it does today), no consent needed on the Claude setting.
    public init(setting: ModelLocationSetting = .claude, offlineOnly: Bool = false, keyPresent: Bool = true,
                cloudConsent: Bool = false, confirmBeforeWrite: Bool = false, allowExternalRuntimes: Bool = false) {
        self.setting = setting
        self.offlineOnly = offlineOnly
        self.keyPresent = keyPresent
        self.cloudConsent = cloudConsent
        self.confirmBeforeWrite = confirmBeforeWrite
        self.allowExternalRuntimes = allowExternalRuntimes
    }
}

/// Everything one routing decision depends on.
public struct ModelRoutingInput: Sendable, Equatable {
    public var purpose: AutopilotModelRequest.Purpose
    /// The tool-call stage of an `act` request, when the engine splits it (PRD 4.4).
    public var stage: ModelCallStage?
    /// The request asked for the purpose's stronger model (`AutopilotModelRequest.escalated`):
    /// on the local tier that means at least `main`.
    public var escalated: Bool
    /// The lowest tier allowed (from hints, or a climb earlier in the task). Rungs only go up.
    public var minimumTier: ModelTier?
    public var providers: [ModelProviderSnapshot]
    public var context: ModelRoutingContext

    public init(purpose: AutopilotModelRequest.Purpose, stage: ModelCallStage? = nil, escalated: Bool = false,
                minimumTier: ModelTier? = nil, providers: [ModelProviderSnapshot], context: ModelRoutingContext) {
        self.purpose = purpose
        self.stage = stage
        self.escalated = escalated
        self.minimumTier = minimumTier
        self.providers = providers
        self.context = context
    }
}

/// A local model that could do the task once downloaded.
public struct ModelDownloadOffer: Sendable, Equatable {
    public var provider: ModelProviderID
    public var bytes: Int64

    public init(provider: ModelProviderID, bytes: Int64) {
        self.provider = provider
        self.bytes = bytes
    }
}

/// Why no provider may answer, with the words to show (PRD 4.3 "None" rung).
public struct ModelRoutingRefusal: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Nothing at all is set up: no model on this Mac and no Claude.
        case noProvider
        /// The Claude path was chosen (or offered) but no cloud provider is registered.
        case claudeNotSetUp
        /// The setting is On this Mac and no model on this Mac is turned on.
        case noLocalModel
        /// Offline only is on and nothing on this Mac can do this now. Never suggests a download.
        case offlineOnly
        /// The setting is On this Mac and no model on this Mac can do this.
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
        /// routes again. `download` is the keyless alternative, offered first when there is one.
        case cloudConsentRequired(download: ModelDownloadOffer?)
        /// The largest model available abstained.
        case noLargerModel(reason: String)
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
            "No model is set up yet. Turn on a model on this Mac, or add an Anthropic API key, in Settings."
        case .claudeNotSetUp:
            "Claude isn't set up. Add an Anthropic API key in Settings."
        case .noLocalModel:
            "There's no model on this Mac yet. Turn one on in Settings, or let Claude help with hard tasks."
        case .offlineOnly:
            "Offline only is on, and no model on this Mac can do this right now. Run it when you're back online, or keep it queued."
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
        case .cloudConsentRequired(let download?):
            "You can do this on this Mac after a one-time download (\(Self.gigabytes(download.bytes))) in Settings. Or allow qalm to send this task to Claude?"
        case .cloudConsentRequired(.none):
            "This needs Claude. Allow qalm to send this task to Claude?"
        case .noLargerModel(let reason):
            "No larger model is available for this: \(reason)"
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
/// 1. On the Claude setting, with Offline only off, it is today's cloud path: the cloud
///    answers, with no consent step and no key check (a missing key surfaces from the call, as
///    today). This is the default, so with no local provider nothing changes.
/// 2. Otherwise the lowest ready local tier that serves the purpose answers, never below the
///    floor (`minimumTier`, and `main` for an escalated request): rungs only go up. At one tier a
///    built-in model comes before an external runtime, then the providers' order. What a provider serves is its `ModelCapabilities` (purposes, call
///    stages, confirm-before-write); the small tier never plans whatever it claims. External
///    runtimes count only with the development flag and never under Offline only.
/// 3. If no local provider can, the cloud answers only on "On this Mac, and offer Claude", with
///    Offline only off, a ready cloud provider, a key, and this task's consent. Never otherwise:
///    a local setting never reaches the cloud silently, even with no local provider at all.
/// 4. Otherwise a typed refusal, most actionable reason first: consent to ask for (naming the
///    download alternative), a download (never under Offline only), a setup step, an
///    unavailable model, then why nothing else can answer.
public struct ModelRoutingPolicy: Sendable, Equatable {
    public init() {}

    /// Whether a provider with `capabilities` may serve a purpose (rule 2).
    public static func serves(_ capabilities: ModelCapabilities, _ purpose: AutopilotModelRequest.Purpose,
                              stage: ModelCallStage? = nil, confirmBeforeWrite: Bool) -> Bool {
        guard capabilities.servedPurposes.contains(purpose) else { return false }
        // PRD 4.3: with only Apple's model, rung 3 (a local plan) does not exist.
        if capabilities.tier == .small, purpose == .plan { return false }
        guard purpose == .act else { return true }
        if let stage {
            guard capabilities.callStages.contains(stage) else { return false }
            if stage == .choose { return true }  // choosing a tool writes nothing
        }
        return !capabilities.actRequiresConfirm || confirmBeforeWrite
    }

    public func route(_ input: ModelRoutingInput) -> ModelRoutingDecision {
        let context = input.context
        let cloud = input.providers.first { $0.kind == .cloud }
        let locals = input.providers.filter { p in
            guard p.kind == .local else { return false }
            if p.id.isExternal { return context.allowExternalRuntimes && !context.offlineOnly }
            return p.isOffline
        }
        func refuse(_ reason: ModelRoutingRefusal.Reason) -> ModelRoutingDecision {
            .refused(ModelRoutingRefusal(purpose: input.purpose, reason: reason))
        }

        // Rule 1: today's cloud path.
        if context.setting == .claude, !context.offlineOnly {
            guard let cloud else { return refuse(.claudeNotSetUp) }
            if let reason = Self.notReady(cloud) { return refuse(reason) }
            return .provider(cloud.id)
        }

        // Rule 2: the lowest local tier that serves, at or above the floor.
        var floor = input.minimumTier ?? .small
        if input.escalated, floor < .main { floor = .main }
        let serving = locals.filter {
            $0.capabilities.tier >= floor
                && Self.serves($0.capabilities, input.purpose, stage: input.stage, confirmBeforeWrite: context.confirmBeforeWrite)
        }
        let ready = serving.enumerated().filter { $0.element.availability.isReady }
        // Lowest tier first; at the same tier a built-in model before an external runtime; then
        // the providers' order.
        func rank(_ e: (offset: Int, element: ModelProviderSnapshot)) -> (Int, Int, Int) {
            (e.element.capabilities.tier.rank, e.element.id.isExternal ? 1 : 0, e.offset)
        }
        if let pick = ready.min(by: { rank($0) < rank($1) }) {
            return .provider(pick.element.id)
        }
        // A download is never suggested while Offline only is on.
        let download: ModelDownloadOffer? = context.offlineOnly ? nil : serving.lazy.compactMap { p -> ModelDownloadOffer? in
            if case .needsDownload(let bytes) = p.availability { return ModelDownloadOffer(provider: p.id, bytes: bytes) }
            return nil
        }.first

        // Rule 3: the cloud, only when offered, online, ready, keyed and consented.
        if context.setting == .onThisMacOfferClaude, !context.offlineOnly, let cloud, cloud.availability.isReady,
           context.keyPresent {
            return context.cloudConsent ? .provider(cloud.id) : refuse(.cloudConsentRequired(download: download))
        }

        // Rule 4: say why, most actionable first.
        if let download { return refuse(.needsDownload(provider: download.provider, bytes: download.bytes)) }
        for local in serving {
            if case .needsSetup(let reason) = local.availability { return refuse(.needsSetup(provider: local.id, reason: reason)) }
        }
        for local in serving {
            if case .unavailable(let reason) = local.availability { return refuse(.unavailable(provider: local.id, reason: reason)) }
        }
        if context.offlineOnly { return refuse(.offlineOnly) }
        if context.setting == .onThisMac { return refuse(locals.isEmpty ? .noLocalModel : .localOnly) }
        // "Offer Claude", and the cloud is out of reach.
        guard let cloud else { return refuse(locals.isEmpty ? .noProvider : .claudeNotSetUp) }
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
