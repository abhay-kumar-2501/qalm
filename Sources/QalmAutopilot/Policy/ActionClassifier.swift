import Foundation
import QalmCore

/// Settles the action class of one call (PRD 8.2): the tool's own class for its input (static
/// class plus per-input refinement), raised to match the effect class the engine settled on.
/// Like effects, a class is fixed in code; the model has no say in it.
public enum ActionClassifier {
    /// Words that mark a blocked control as a purchase rather than a credential or consent step.
    static let purchaseWords = ["buy", "purchase", "pay", "order", "checkout", "check out", "subscribe", "donate",
                                "transfer", "upgrade", "book", "kaufen", "bezahlen", "bestellen", "acheter", "payer",
                                "commander", "comprar", "pagar", "pedir"]

    /// The class a bare effect implies, for a tool that declares none.
    public static func fallback(for effect: ToolEffect) -> ActionClass {
        switch effect {
        case .read: .readLocal
        case .localReversible: .writeLocal
        case .destructive: .destructiveOther
        case .outward: .outwardOther
        case .settings: .settingsApp
        case .blocked: .secretEntry
        }
    }

    /// The class of an AX action from the effect its live target was classified as: a
    /// commit-classified press is `submit.form`, a settings control `settings.app`.
    public static func axClass(for effect: ToolEffect) -> ActionClass {
        switch effect {
        case .read: .readLocal
        case .localReversible: .writeLocal
        case .destructive: .destructiveOther
        case .outward: .submitForm
        case .settings: .settingsApp
        case .blocked: .secretEntry
        }
    }

    /// The class of one call.
    /// - Parameters:
    ///   - declared: `tool.actionClass(for: input)`.
    ///   - effect: the effect class after every raise (per input, live target, second opinion,
    ///     the tainted-URL rule).
    ///   - input: the call's input (a URL with data in it makes an outward call `network.fetch`).
    ///   - blockedReason: the gate's or the classifier's reason, for a blocked call.
    public static func classify(declared: ActionClass?, effect: ToolEffect, input: JSON, blockedReason: String? = nil) -> ActionClass {
        if effect == .blocked {
            if declared == .purchaseCommit || declared == .secretEntry { return declared! }
            let text = (blockedReason ?? "").lowercased()
            let words = text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            let padded = " " + words.joined(separator: " ") + " "
            return purchaseWords.contains(where: { padded.contains(" \($0) ") }) ? .purchaseCommit : .secretEntry
        }
        guard let declared else {
            if effect == .outward, hasURLWithData(input) { return .networkFetch }
            return fallback(for: effect)
        }
        // A class that runs without a grant cannot describe a call raised to outward or settings.
        if declared.grantability == .notNeeded {
            switch effect {
            case .outward: return hasURLWithData(input) ? .networkFetch : .outwardOther
            case .settings: return .settingsApp
            default: return declared
            }
        }
        return declared
    }

    /// True when a string in `input` is a non-file URL with a query or fragment.
    public static func hasURLWithData(_ input: JSON) -> Bool {
        TaintTracker.strings(in: input).contains { s in
            guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
                  scheme != "file" else { return false }
            return !(url.query ?? "").isEmpty || !(url.fragment ?? "").isEmpty
        }
    }
}
