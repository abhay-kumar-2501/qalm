import Foundation
import QalmCore

/// The sheet or dialog an element sits inside: its AX role (`AXSheet`, `AXDialog`) and label.
public struct AXContainer: Sendable, Equatable {
    public var role: String
    public var label: String
    /// The container's `AXIdentifier` / subrole: an `NSSavePanel` sheet says "save-panel".
    public var identifier: String?
    public var subrole: String?

    public init(role: String, label: String = "", identifier: String? = nil, subrole: String? = nil) {
        self.role = role
        self.label = label
        self.identifier = identifier
        self.subrole = subrole
    }
}

/// What the engine knows about an AX target before acting on it.
public struct AXTargetInfo: Sendable, Equatable {
    public var appBundleID: String
    public var role: String
    public var subrole: String?
    /// Title, description or label, whichever the element has.
    public var label: String
    public var identifier: String?
    public var windowTitle: String?
    /// The element is its window's default button (`AXDefaultButton`).
    public var isDefaultButton: Bool
    /// For `ax_menu`: the path, top-level menu first ("File", "Export…").
    public var menuPath: [String]?
    /// The nearest enclosing sheet or dialog, when there is one.
    public var container: AXContainer?

    public init(appBundleID: String, role: String, subrole: String? = nil, label: String, identifier: String? = nil,
                windowTitle: String? = nil, isDefaultButton: Bool = false, menuPath: [String]? = nil,
                container: AXContainer? = nil) {
        self.appBundleID = appBundleID
        self.role = role
        self.subrole = subrole
        self.label = label
        self.identifier = identifier
        self.windowTitle = windowTitle
        self.isDefaultButton = isDefaultButton
        self.menuPath = menuPath
        self.container = container
    }
}

/// The class the classifier assigned, and why.
public struct AXClassification: Sendable, Equatable {
    public var effect: ToolEffect
    public var reason: String
    /// Set when the action may not run at all, whatever the user says (Mail's and Messages's Send
    /// controls in v2). The text says what Autopilot does instead.
    public var refusal: String?
    /// True when a lexicon word, the default-button rule or the menu rule matched. When false the
    /// Haiku classifier gives a second opinion (10A.5).
    public var matchedRule: Bool
    /// The action class this press belongs to when it is more specific than its effect (a save
    /// is a `writeOverwrite`). The engine does not read it yet.
    public var actionClass: ActionClass?

    public init(effect: ToolEffect, reason: String, refusal: String? = nil, matchedRule: Bool, actionClass: ActionClass? = nil) {
        self.effect = effect
        self.reason = reason
        self.refusal = refusal
        self.matchedRule = matchedRule
        self.actionClass = actionClass
    }
}

/// Lexicon classifier for `ax_press`, `ax_press_at` and `ax_menu` (10A.5 "Classifying AX
/// actions"). Deterministic; the Haiku second opinion may raise its class, never lower it.
public enum AXClassifier {
    /// Word stems, with their forms in English and in German, French and Spanish (the system
    /// languages most likely on this Mac besides English). Matched on word boundaries,
    /// case- and diacritic-insensitively.
    static let blockedWords = [
        "buy", "buying", "purchase", "pay", "paying", "payment", "order", "place order", "checkout", "check out",
        "subscribe", "subscription", "agree", "i agree", "accept", "allow", "install", "sign in", "signin",
        "sign up", "log in", "login", "transfer", "donate", "upgrade", "trust", "authorize", "authorise",
        "kaufen", "bezahlen", "bestellen", "anmelden", "akzeptieren", "zustimmen", "installieren",
        "acheter", "payer", "commander", "connexion", "se connecter", "accepter", "installer",
        "comprar", "pagar", "pedir", "iniciar sesion", "aceptar", "instalar",
    ]
    static let outwardWords = [
        "send", "sending", "post", "posting", "submit", "publish", "reply", "reply all", "forward", "share",
        "invite", "confirm", "tweet", "upload", "broadcast", "notify",
        "senden", "absenden", "antworten", "teilen", "veroffentlichen", "einladen", "bestatigen",
        "envoyer", "repondre", "partager", "publier", "inviter", "confirmer",
        "enviar", "responder", "compartir", "publicar", "invitar", "confirmar",
    ]
    static let destructiveWords = [
        "delete", "deleting", "remove", "erase", "empty", "trash", "move to trash", "clear", "discard",
        "replace", "overwrite", "revert", "reset", "uninstall", "wipe", "destroy", "don't save", "dont save",
        "loschen", "entfernen", "leeren", "verwerfen", "ersetzen",
        "supprimer", "effacer", "vider", "remplacer",
        "eliminar", "borrar", "vaciar", "reemplazar", "descartar",
    ]
    static let settingsWords = ["settings", "preferences", "einstellungen", "reglages", "preferencias", "ajustes"]

    /// Menu items that are safe without a confirmation (10A.5: New, Open, Save inside the roots,
    /// Find, View and Window items). Matched on the item's title without a trailing ellipsis.
    static let safeMenuItems: Set<String> = [
        "new", "new window", "new document", "new tab", "open", "open recent", "save", "save as", "export",
        "export as", "export as pdf", "duplicate", "find", "find next", "find previous", "use selection for find",
        "copy", "select all",
    ]
    /// Top-level menus whose items are all safe.
    static let safeMenus: Set<String> = ["view", "window"]

    /// Apps whose Send control is never pressable in v2: Autopilot leaves the draft (10A.5).
    static let noSendApps: Set<String> = ["com.apple.mail", "com.apple.MobileSMS", "com.apple.iChat"]

    public static func classify(_ target: AXTargetInfo) -> AXClassification {
        let text = normalise(target.label + " " + splitCamel(target.identifier ?? ""))

        if let path = target.menuPath { return classifyMenu(path, target: target) }

        let blocked = firstMatch(in: text, of: blockedWords)
        let outward = firstMatch(in: text, of: outwardWords)
        let destructive = firstMatch(in: text, of: destructiveWords)

        if noSendApps.contains(target.appBundleID), let word = outward,
           ["send", "sending", "senden", "absenden", "envoyer", "enviar", "reply", "reply all", "forward"].contains(word)
            || isSendIdentifier(target.identifier) {
            return AXClassification(effect: .blocked, reason: "the \(word) control of a mail or message app",
                                    refusal: "A background task never sends. The draft is left open for you to send.",
                                    matchedRule: true)
        }
        if let word = blocked {
            return AXClassification(effect: .blocked, reason: "the control says \u{201C}\(word)\u{201D}",
                                    refusal: nil, matchedRule: true)
        }
        if let word = outward {
            return AXClassification(effect: .outward, reason: "the control says \u{201C}\(word)\u{201D}",
                                    refusal: nil, matchedRule: true)
        }
        if let word = destructive {
            return AXClassification(effect: .destructive, reason: "the control says \u{201C}\(word)\u{201D}",
                                    refusal: nil, matchedRule: true)
        }
        if target.isDefaultButton, let sheet = target.container, sheet.role == "AXSheet",
           !noSendApps.contains(target.appBundleID), isSaveLabel(target.label), looksLikeSavePanel(sheet) {
            return AXClassification(effect: .localReversible,
                                    reason: "the default Save button of a save sheet (a local save of a document)",
                                    refusal: nil, matchedRule: true, actionClass: .writeOverwrite)
        }
        if target.isDefaultButton {
            return AXClassification(effect: .outward, reason: "it is the window's default button",
                                    refusal: nil, matchedRule: true)
        }
        if firstMatch(in: text, of: settingsWords) != nil {
            return AXClassification(effect: .settings, reason: "it changes a preference", refusal: nil, matchedRule: true)
        }
        return AXClassification(effect: .localReversible, reason: "no commit word", refusal: nil, matchedRule: false)
    }

    static let saveWords: Set<String> = [
        "save", "save as", "export", "sichern", "speichern", "enregistrer", "guardar",
    ]
    static let savePanelWords = ["save", "export", "speichern", "sichern", "enregistrer", "guardar"]

    /// A button that saves or exports ("Save", "Export…", "Speichern").
    static func isSaveLabel(_ label: String) -> Bool {
        saveWords.contains(normalise(stripEllipsis(label)))
    }

    /// A sheet is a save or export panel only when the system says so: `NSSavePanel`'s
    /// identifier ("save-panel") or subrole. A label alone (or none) is not evidence: an
    /// app-drawn sheet with a "Save" button could submit anything, so it stays outward.
    static func looksLikeSavePanel(_ sheet: AXContainer) -> Bool {
        let marks = [sheet.identifier, sheet.subrole].compactMap { $0?.lowercased() }
        return marks.contains { $0.contains("save-panel") || $0.contains("savepanel") || $0.contains("nssavepanel") }
    }

    static func classifyMenu(_ path: [String], target: AXTargetInfo) -> AXClassification {
        let items = path.map { normalise(stripEllipsis($0)) }
        let leaf = items.last ?? ""
        var lexicon = target
        lexicon.menuPath = nil
        lexicon.label = path.last ?? ""
        lexicon.isDefaultButton = false
        let byWords = classify(lexicon)
        if byWords.matchedRule { return byWords }
        if items.contains(where: { firstMatch(in: $0, of: settingsWords) != nil }) {
            return AXClassification(effect: .settings, reason: "it opens or changes preferences", refusal: nil, matchedRule: true)
        }
        if let top = items.first, safeMenus.contains(top) {
            return AXClassification(effect: .localReversible, reason: "a \(top) menu item", refusal: nil, matchedRule: true)
        }
        if safeMenuItems.contains(leaf) {
            return AXClassification(effect: .localReversible, reason: "a safe menu item", refusal: nil, matchedRule: true)
        }
        return AXClassification(effect: .outward, reason: "the menu item \u{201C}\(path.last ?? "")\u{201D} is not on the safe list",
                                refusal: nil, matchedRule: true)
    }

    // MARK: Text helpers

    static func normalise(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    static func stripEllipsis(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        while t.hasSuffix("\u{2026}") || t.hasSuffix(".") { t.removeLast() }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// The first lexicon entry found on word boundaries in `text` (longest entries first, so
    /// "move to trash" wins over "trash").
    static func firstMatch(in text: String, of words: [String]) -> String? {
        let cleaned = String(text.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
        let tokens = " " + cleaned.split(separator: " ").joined(separator: " ") + " "
        for word in words.sorted(by: { $0.count > $1.count }) where tokens.contains(" " + word + " ") {
            return word
        }
        return nil
    }

    /// "sendButton" becomes "send button", so identifiers match the lexicon too.
    static func splitCamel(_ s: String) -> String {
        var out = ""
        var previousLower = false
        for ch in s {
            if ch.isUppercase && previousLower { out.append(" ") }
            out.append(ch.isLetter || ch.isNumber ? Character(ch.lowercased()) : " ")
            previousLower = ch.isLowercase
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    static func isSendIdentifier(_ identifier: String?) -> Bool {
        guard let id = identifier?.lowercased() else { return false }
        return id.contains("send")
    }
}
