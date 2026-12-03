import Foundation

// Autopilot contract revision r4, additive types (on-device agent PRD 4.2, phase OD1).
//
// Everything here is new: no existing type changes shape, so v3 conformers compile and behave as
// before. Two members the PRD places on existing types live beside them instead, because the
// files that hold those types are owned by open pull requests:
// - `AutopilotModelRequest.hints` is `AutopilotModelHints`, passed alongside the request
//   (`AutopilotModelProvider.turn(_:hints:)`). Follow-up: move it onto the request (default nil)
//   once AutopilotModel.swift is free.
// - `AutopilotModelError.needsLargerModel(reason:)` and `.providerUnavailable(_:)` are the cases
//   of `AutopilotProviderError`. Follow-up: fold them into `AutopilotModelError` the same way.
//
// Nothing in the engine uses these types yet (see `RoutedAutopilotModel`).

// MARK: - Capabilities

/// How strong a model is, lowest first (PRD 4.2). Routing climbs tiers and never steps down.
public enum ModelTier: String, Sendable, Codable, CaseIterable, Comparable {
    /// Apple's on-device model: classify, bind, choose, short read, independent verifier.
    case small
    /// The default downloaded model (a 3 to 4B model in the inference service): act, read.
    case main
    /// The opt-in larger local model: short local plans as well.
    case large
    /// A cloud model (Claude). Everything, with per-task consent from a local setting.
    case frontier

    /// Position on the ladder, 0 for `small`.
    public var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// The next tier up, or nil at the top.
    public var next: ModelTier? {
        let all = Self.allCases
        let i = rank + 1
        return i < all.count ? all[i] : nil
    }

    public static func < (lhs: ModelTier, rhs: ModelTier) -> Bool { lhs.rank < rhs.rank }
}

/// How a provider holds a reply to a JSON schema (PRD 4.2, 4.4).
public enum ModelSchemaSupport: String, Sendable, Codable, CaseIterable {
    /// Constrained decoding: the reply cannot leave the schema (GBNF, JSON-schema grammars,
    /// Anthropic structured outputs).
    case grammar
    /// Guided generation: the runtime steers toward the schema (Apple `DynamicGenerationSchema`).
    case guided
    /// The schema is only described in the prompt; replies must be validated in code.
    case promptOnly
}

/// What a provider can do, read at run time (PRD 4.2). A value: the router decides from it
/// without calling the provider.
public struct ModelCapabilities: Sendable, Equatable, Codable {
    public var tier: ModelTier
    /// Context window in tokens, as read from the runtime (never hardcoded by callers).
    public var contextTokens: Int
    /// Largest reply in tokens.
    public var maxOutputTokens: Int
    public var schemaSupport: ModelSchemaSupport
    /// Can choose a tool and fill its arguments in one call (else the two-stage call, PRD 4.4).
    public var singlePassToolCalls: Bool
    /// Accepts argument enums built at run time (live element refs, blackboard keys).
    public var runtimeEnums: Bool
    public var acceptsImages: Bool
    /// Reuses a byte-stable prompt prefix across calls (prompt or KV cache).
    public var reusesPrefix: Bool
    /// Runs entirely on this Mac: nothing it is given leaves the machine. The router treats
    /// only offline providers as local, and Offline only never picks one that is not.
    public var offline: Bool
    /// Memory the model holds inside qalm's own processes while loaded (0 when OS-managed or
    /// another process holds it). Checked against the 4 GB loaded-model budget (PRD 8.1).
    public var residentBytes: Int64

    public init(tier: ModelTier, contextTokens: Int, maxOutputTokens: Int, schemaSupport: ModelSchemaSupport,
                singlePassToolCalls: Bool, runtimeEnums: Bool, acceptsImages: Bool, reusesPrefix: Bool,
                offline: Bool, residentBytes: Int64) {
        self.tier = tier
        self.contextTokens = contextTokens
        self.maxOutputTokens = maxOutputTokens
        self.schemaSupport = schemaSupport
        self.singlePassToolCalls = singlePassToolCalls
        self.runtimeEnums = runtimeEnums
        self.acceptsImages = acceptsImages
        self.reusesPrefix = reusesPrefix
        self.offline = offline
        self.residentBytes = residentBytes
    }

    /// The loaded-model budget inside qalm (owner decision, PRD 8.1): 4 GB.
    public static let loadedModelBudgetBytes: Int64 = 4 * 1_000_000_000

    /// Whether the model fits the loaded-model budget.
    public var fitsLoadedModelBudget: Bool { residentBytes <= Self.loadedModelBudgetBytes }

    /// Today's cloud path (Claude through `LiveAutopilotModel`). `contextTokens` is a
    /// conservative floor; nothing budgets the cloud path by it today. `maxOutputTokens` is the
    /// largest `max_tokens` qalm sends (`MessagesRequest.maxTokens` for `.chat`).
    public static let anthropicFrontier = ModelCapabilities(
        tier: .frontier, contextTokens: 200_000, maxOutputTokens: 64_000, schemaSupport: .grammar,
        singlePassToolCalls: true, runtimeEnums: true, acceptsImages: true, reusesPrefix: true,
        offline: false, residentBytes: 0)
}

/// Whether a provider can answer now (PRD 4.2). Probed lazily, never at launch (PRD 8.1).
public enum ModelAvailability: Sendable, Equatable {
    case ready
    /// The weights are not on this Mac yet; one download of `bytes` fixes it.
    case needsDownload(bytes: Int64)
    /// Something the user can change (turn on Apple Intelligence, finish a download), in words.
    case needsSetup(reason: String)
    /// Not usable here (unsupported Mac, no memory headroom, region), in words.
    case unavailable(reason: String)

    public var isReady: Bool { self == .ready }
}

// MARK: - Provider identity

/// A provider's stable id (PRD 4.2 table): `anthropic`, `apple.system`, `llama.<model>`,
/// `external.<runtime>`. Local ids double as the model id pricing sees, which charges $0 for
/// them (`AutopilotPriceTable.chargedCost(of:model:)`).
public struct ModelProviderID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// Today's cloud provider.
    public static let anthropic: ModelProviderID = "anthropic"
    /// Apple's on-device model.
    public static let appleSystem: ModelProviderID = "apple.system"

    /// Namespaces that run on this Mac. An id is local only as `<namespace>.<name>` with a
    /// non-empty name, so "llama" alone or "claude-opus-5-5" is never local (and never free).
    public static let localNamespaces: Set<String> = ["apple", "llama", "external"]

    /// Whether this id names a model that runs on this Mac.
    public var isLocal: Bool {
        guard let dot = rawValue.firstIndex(of: ".") else { return false }
        let namespace = String(rawValue[..<dot])
        let name = rawValue[rawValue.index(after: dot)...]
        return Self.localNamespaces.contains(namespace) && !name.isEmpty
    }
}

// MARK: - Request hints

/// What the engine can tell a local provider beyond the request (PRD 4.2 `hints`). The cloud
/// ignores it. Passed alongside `AutopilotModelRequest` until it can become a request member.
public struct AutopilotModelHints: Sendable, Equatable {
    /// Argument enums built at run time, keyed by tool name then argument name: live element
    /// refs, blackboard keys, calendar names. A grammar-backed provider constrains to them.
    public var argumentEnums: [String: [String: [String]]]
    /// The lowest tier allowed to answer (a climb the engine already knows it needs).
    public var minimumTier: ModelTier?

    public init(argumentEnums: [String: [String: [String]]] = [:], minimumTier: ModelTier? = nil) {
        self.argumentEnums = argumentEnums
        self.minimumTier = minimumTier
    }
}

// MARK: - Errors

/// Provider and routing failures (PRD 4.2). Kept apart from `AutopilotModelError` for now; see
/// the note at the top of this file.
public enum AutopilotProviderError: Error, Sendable, Equatable {
    /// The provider abstained ("cannot"): the task climbs one rung. Not a failure.
    case needsLargerModel(reason: String)
    /// No provider may answer: the honest refusal, with a reason in plain words.
    case providerUnavailable(ModelRoutingRefusal)

    /// What to tell the user.
    public var userMessage: String {
        switch self {
        case .needsLargerModel(let reason): reason
        case .providerUnavailable(let refusal): refusal.message
        }
    }
}

// MARK: - Provider

/// One model behind the seam (PRD 4.2): Claude today, Apple's model and the inference service
/// later. Refines `AutopilotModel`, so `turn(_:)` keeps its contract (honour cancellation at once).
public protocol AutopilotModelProvider: AutopilotModel {
    var id: ModelProviderID { get }
    var capabilities: ModelCapabilities { get }
    /// Whether the provider can answer now. Cheap and lazy: no model load, no network.
    func availability() async -> ModelAvailability
    /// Tokens `request` would take in this provider's context (the provider's tokenizer, or a
    /// conservative estimate that never undercounts badly). For the budgeter, which refuses
    /// rather than truncates.
    func tokenCount(_ request: AutopilotModelRequest) async -> Int
    /// One turn with run-time hints. Throws `AutopilotProviderError.needsLargerModel` to climb.
    func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn
}

public extension AutopilotModelProvider {
    /// Providers that cannot use hints (the cloud) answer the plain request.
    func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn {
        try await turn(request)
    }
}

/// A tokenizer-free estimate for providers without one (the cloud, until counting is wired).
public enum ModelTokenEstimate {
    /// Every byte of the system prompt, messages, tools and schema as sent, at three bytes a
    /// token, rounded up: above the usual three-and-a-half to four characters a token for
    /// English, so a budget built on it errs toward refusing.
    public static func conservative(_ request: AutopilotModelRequest) -> Int {
        var bytes = request.system.utf8.count
        bytes += request.messages.reduce(0) { $0 + $1.encoded().count }
        bytes += request.tools.reduce(0) { $0 + $1.encoded().count }
        if let schema = request.outputSchema { bytes += schema.encoded().count }
        return (bytes + 2) / 3
    }
}

// MARK: - Pricing

public extension AutopilotPriceTable {
    /// What a response costs, with local models free (PRD 4.2: a $0 row per local provider id,
    /// so `Usage` is unchanged). Cloud ids price exactly as `cost(of:model:)`; an unknown id
    /// still prices as the default model, so nothing unrecognised ever looks free. Rows cannot
    /// carry the zero rates themselves: `price(for:)` ignores any row that is not `isUsable`.
    /// Follow-up: the engine's `account` switches to this when it is wired to the router.
    func chargedCost(of usage: Usage, model: String) -> Double {
        ModelProviderID(model).isLocal ? 0 : cost(of: usage, model: model)
    }
}
