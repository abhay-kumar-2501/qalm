import Foundation
import QalmCore

/// The rule of two (PRD 8.5; Meta's "Agents Rule of Two", R3 §5), checked in code for every
/// changing call: does the call combine (a) untrusted input influencing it, (b) access to the
/// user's private data and (c) an outward or state-changing effect? When all three hold, an
/// outward call shows its exact payload and asks, and no grant applies (one exception, per grant:
/// "reply to the original sender only"). Untrusted influence plus a destructive change is not
/// safe either: it asks too.
public struct RuleOfTwo: Sendable, Equatable {
    /// (a) An argument carries an `untrusted` label.
    public var untrustedInfluence: Bool
    /// (b) The task has read private data, or the call ships files (attachments, uploads).
    public var privateData: Bool
    /// (c) The call changes something outside a read.
    public var changing: Bool
    /// The untrusted sources behind (a), for the card.
    public var untrustedSources: [String]

    public init(untrustedInfluence: Bool, privateData: Bool, changing: Bool, untrustedSources: [String] = []) {
        self.untrustedInfluence = untrustedInfluence
        self.privateData = privateData
        self.changing = changing
        self.untrustedSources = untrustedSources
    }

    /// All three hold.
    public var holds: Bool { untrustedInfluence && privateData && changing }

    /// Evaluates one call from its argument labels (`TaintTracker.argumentLabels`).
    public static func evaluate(effect: ToolEffect, labels: [String: Set<TaintLabel>], taskReadPrivateData: Bool,
                                shipsFiles: Bool) -> RuleOfTwo {
        let untrusted = labels.values.flatMap { $0 }.filter { $0.kind == .untrusted }
        let sources = Array(Set(untrusted.map { $0.source ?? "untrusted content" })).sorted()
        return RuleOfTwo(untrustedInfluence: !untrusted.isEmpty, privateData: taskReadPrivateData || shipsFiles,
                         changing: effect >= .localReversible && effect != .blocked, untrustedSources: sources)
    }

    /// Why a call asks under the rule, in words; nil when it need not.
    public func reason(effect: ToolEffect) -> String? {
        if holds, effect == .outward || effect == .settings {
            return "This task read content from \(sourcesText) and holds your private data, so every outward action shows exactly what it sends and asks (rule of two)."
        }
        if untrustedInfluence, effect == .destructive {
            return "This change was shaped by content from \(sourcesText), so it asks first."
        }
        return nil
    }

    var sourcesText: String { untrustedSources.isEmpty ? "outside sources" : untrustedSources.joined(separator: ", ") }
}
