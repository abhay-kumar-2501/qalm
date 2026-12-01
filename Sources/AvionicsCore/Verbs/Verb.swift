import Foundation

// Verb contracts, spec section 3.7. A verb is one capability of one feature, callable by name.
// Frozen.

public enum VerbEffect: Sendable, Comparable { case benign, destructive, outward }

public struct VerbParameter: Sendable {
    public enum Kind: Sendable { case text, number(ClosedRange<Double>), flag, choice([String]), app, file, url, duration }
    public let name: String, title: String, kind: Kind, isRequired: Bool

    public init(name: String, title: String, kind: Kind, isRequired: Bool = true) {
        self.name = name
        self.title = title
        self.kind = kind
        self.isRequired = isRequired
    }
}

/// A parameter value. One case per `VerbParameter.Kind`; rule files store it as JSON
/// (`{"text": "Desk"}`, `{"number": 30}`, `{"duration": 600}` ...).
public enum VerbValue: Sendable, Equatable, Hashable, Codable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case choice(String)
    case app(bundleID: String)
    case file(URL)
    case url(URL)
    case duration(seconds: Double)

    public var text: String? { if case .text(let v) = self { v } else { nil } }
    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var flag: Bool? { if case .flag(let v) = self { v } else { nil } }
    public var choice: String? { if case .choice(let v) = self { v } else { nil } }
    public var bundleID: String? { if case .app(let v) = self { v } else { nil } }
    public var fileURL: URL? { if case .file(let v) = self { v } else { nil } }
    public var url: URL? { if case .url(let v) = self { v } else { nil } }
    public var seconds: Double? { if case .duration(let v) = self { v } else { nil } }

    /// Whether this value fits a parameter kind (a number inside the range, a listed choice ...).
    public func fits(_ kind: VerbParameter.Kind) -> Bool {
        switch (kind, self) {
        case (.text, .text), (.flag, .flag), (.app, .app), (.file, .file), (.url, .url): return true
        case (.number(let range), .number(let v)): return range.contains(v)
        case (.choice(let options), .choice(let v)): return options.contains(v)
        case (.duration, .duration(let s)): return s >= 0
        default: return false
        }
    }
}

public struct Verb: Sendable, Identifiable {
    public let id: String                            // "<feature>.<verb>", e.g. "control.setVolume"
    public let title: String
    public let feature: FeatureID                    // the owner; exactly one
    public let parameters: [VerbParameter]
    /// Fixed in code. A verb may compute a higher class from its parameters (a script marked dangerous), never a lower one.
    public let effect: @MainActor @Sendable ([String: VerbValue]) -> VerbEffect
    /// Leaves this verb can change; used by the Automations loop guard.
    public let affects: [MetricID]
    /// What it would do now, in one sentence, changing nothing. Used by Test run and plan cards.
    public let describe: @MainActor @Sendable ([String: VerbValue]) async -> String
    public let run: @MainActor @Sendable ([String: VerbValue], VerbContext) async -> VerbOutcome

    public init(id: String, title: String, feature: FeatureID, parameters: [VerbParameter] = [],
                effect: @escaping @MainActor @Sendable ([String: VerbValue]) -> VerbEffect,
                affects: [MetricID] = [],
                describe: @escaping @MainActor @Sendable ([String: VerbValue]) async -> String,
                run: @escaping @MainActor @Sendable ([String: VerbValue], VerbContext) async -> VerbOutcome) {
        self.id = id
        self.title = title
        self.feature = feature
        self.parameters = parameters
        self.effect = effect
        self.affects = affects
        self.describe = describe
        self.run = run
    }

    /// Convenience for a verb whose class never depends on its parameters.
    public init(id: String, title: String, feature: FeatureID, parameters: [VerbParameter] = [],
                effect: VerbEffect, affects: [MetricID] = [],
                describe: @escaping @MainActor @Sendable ([String: VerbValue]) async -> String,
                run: @escaping @MainActor @Sendable ([String: VerbValue], VerbContext) async -> VerbOutcome) {
        self.init(id: id, title: title, feature: feature, parameters: parameters, effect: { _ in effect },
                  affects: affects, describe: describe, run: run)
    }

    /// Problems with `params` against `parameters`: a missing required one, a value of the wrong
    /// kind or out of range, or a name the verb does not take. Empty means valid.
    public func validate(_ params: [String: VerbValue]) -> [String] {
        var problems: [String] = []
        for p in parameters {
            if let value = params[p.name] {
                if !value.fits(p.kind) { problems.append("\(p.title): unexpected value") }
            } else if p.isRequired {
                problems.append("\(p.title) is required")
            }
        }
        let known = Set(parameters.map(\.name))
        for name in params.keys.sorted() where !known.contains(name) {
            problems.append("unknown parameter \(name)")
        }
        return problems
    }
}

/// Who started a verb call.
public enum Initiator: Sendable, Equatable, Hashable {
    case user
    case automation(ruleID: String)
    case autopilot(taskID: TaskID)
}

public struct VerbContext: Sendable {
    public let initiator: Initiator   // .user, .automation(ruleID), .autopilot(taskID)
    public init(initiator: Initiator) { self.initiator = initiator }
}

public enum VerbOutcome: Sendable, Equatable { case done(String?), failed(String), declined }

@MainActor public protocol VerbRegistering: AnyObject {
    func register(_ verb: Verb)                      // in the owning feature's start(); removed in stop()
    func verb(_ id: String) -> Verb?
    var all: [Verb] { get }
    /// Removes every verb `feature` registered: call it from the feature's `stop()`. (Addition to
    /// 3.7, which says verbs are "removed in stop()" but had no way to remove them.)
    func unregisterAll(for feature: FeatureID)
}
