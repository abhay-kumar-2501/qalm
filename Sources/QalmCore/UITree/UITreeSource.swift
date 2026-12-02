import Foundation

// The seam a perception source and its action driver implement, and what TreeSession returns
// (Phase 3 design §0A.1).

public enum TreeQuery: Sendable, Equatable {
    case full, skeleton, diff, search(String), crop(UIRef, maxEdge: Int)
}

public struct UIObservation: Sendable, Equatable {
    public enum Kind: String, Sendable { case full, skeleton, diff, search, crop }
    public var rev: Int, kind: Kind
    /// The line format; untrusted.
    public var text: String
    /// Whether the token cap cut anything (the text says what).
    public var cut: Bool
    /// Only for `.crop`.
    public var jpeg: Data?
}

public struct UIOutcome: Sendable, Equatable {
    public enum Effect: String, Sendable { case changed, noChange = "no change", unexpected, gone, navigated }
    public var effect: Effect, observation: UIObservation, readback: String?
    /// The ref was re-resolved to a re-created element by its key (said in the result).
    public var rebound: Bool
}

public struct WalkBudget: Sendable, Equatable {
    public var maxNodes: Int
    public init(maxNodes: Int = 3_000) { self.maxNodes = maxNodes }
}

public struct SettleReport: Sendable, Equatable {
    public var quiet: Bool, navigated: Bool
    public init(quiet: Bool = true, navigated: Bool = false) { (self.quiet, self.navigated) = (quiet, navigated) }
}

/// A live re-read of a target: classifier input, its current `key` (must match the ref's) and the
/// binding digest a confirmation names.
public struct TargetFacts: Sendable, Equatable {
    public var role: String, name: String, key: String, digest: String, extra: [String: String]
    public init(role: String, name: String, key: String, digest: String, extra: [String: String] = [:]) {
        (self.role, self.name, self.key, self.digest, self.extra) = (role, name, key, digest, extra)
    }
}

public struct ActionReport: Sendable, Equatable {
    public var ok: Bool, readback: String?, reason: String?
    public init(ok: Bool = true, readback: String? = nil, reason: String? = nil) {
        (self.ok, self.readback, self.reason) = (ok, readback, reason)
    }
}

/// Where a tree comes from: web DOM (P3), AX (P7), CDP (P8), VM guest (P9). Ids are unique per
/// live element; keys are built from stable anchors (see `RawUINode.key`).
/// A source must never call back into its own `TreeSession`: calls run one at a time, so it would deadlock.
public protocol PerceptionSource: Sendable {
    var kind: String { get }
    func walk(root: SourceIdentity?, budget: WalkBudget) async throws -> RawTree
    /// Event-driven: resolves when the UI is quiet or at `cap`. The core never sleeps.
    func settle(cap: Duration) async -> SettleReport
    func crop(_ id: SourceIdentity, maxEdge: Int) async throws -> Data
}

/// Like a source, a driver must never call back into its own `TreeSession` (calls run one at a time).
public protocol ActionDriver: Sendable {
    /// Throws `UITreeError.targetGone` when the element no longer exists.
    func facts(_ id: SourceIdentity) async throws -> TargetFacts
    func perform(_ id: SourceIdentity?, _ action: UIAction) async throws -> ActionReport
}
