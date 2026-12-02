import Foundation
import QalmCore

/// The fixed tool-set catalogue (PRD 4.6 item 3). A step names one profile; its conversation is
/// offered exactly that profile's tools, in registration order, then the control tools. The list
/// is frozen when the conversation starts, so every step on the same profile reads the same
/// cached prefix.
///
/// Membership is by tool name, so v2 tools need no new metadata. A tool no profile claims (a
/// tools target's newer tool, a test fake) belongs to `system`.
enum Toolsets {
    static let catalogue = ["files", "mail", "calendar", "notes-docs", "web", "ax", "vision", "system"]

    private struct Rule {
        var prefixes: [String] = []
        var names: Set<String> = []
        func matches(_ tool: String) -> Bool { names.contains(tool) || prefixes.contains { tool.hasPrefix($0) } }
    }

    private static let rules: [String: Rule] = [
        "files": Rule(prefixes: ["files_", "finder_", "places_"], names: ["documents_open", "frontmost_document"]),
        "mail": Rule(prefixes: ["mail_", "messages_", "contacts_"]),
        "calendar": Rule(prefixes: ["calendar_", "reminders_", "contacts_"]),
        "notes-docs": Rule(prefixes: ["notes_"], names: ["documents_open", "frontmost_document", "files_read_text",
                                                          "files_stat", "files_list", "files_search"]),
        "web": Rule(prefixes: ["safari_"], names: ["urls_open"]),
        "ax": Rule(names: ["ax_snapshot", "ax_press", "ax_set_value", "ax_menu", "apps_open"]),
        "vision": Rule(names: ["window_screenshot", "ax_press_at", "ax_snapshot"]),
        "system": Rule(prefixes: ["shortcuts_", "verb", "music_", "places_"], names: ["apps_open", "urls_open", "frontmost_document"]),
    ]

    static func exists(_ toolset: String) -> Bool { rules[toolset] != nil }

    /// True when `tool` belongs to `toolset`.
    static func contains(_ toolset: String, tool: String) -> Bool {
        guard let rule = rules[toolset] else { return false }
        if rule.matches(tool) { return true }
        return toolset == "system" && !rules.values.contains { $0.matches(tool) }
    }

    /// Web and vision steps get the larger action allowance (PRD 4.3 "Act").
    static func allowance(toolset: String, surface: ToolSurface) -> Int {
        toolset == "web" || toolset == "vision" || surface == .web || surface == .vision ? 30 : 12
    }

    /// The profile a step on `app` most likely needs, for a planner that left it out.
    static func defaultToolset(app: String?, surface: ToolSurface) -> String {
        switch surface {
        case .ax: return "ax"
        case .vision: return "vision"
        case .web: return "web"
        default: break
        }
        switch app {
        case "com.apple.mail", "com.apple.MobileSMS": return "mail"
        case "com.apple.iCal", "com.apple.reminders": return "calendar"
        case "com.apple.Notes", "com.apple.TextEdit", "com.apple.Preview": return "notes-docs"
        case "com.apple.Safari": return "web"
        case "com.apple.finder", nil: return "files"
        default: return "system"
        }
    }
}

/// The least effect an action class implies (PRD 4.3 validation: a step's effect is at least the
/// static class of what it plans to do).
enum ActionClassEffects {
    static func minimumEffect(for actionClass: ActionClass?) -> ToolEffect {
        guard let raw = actionClass?.rawValue.lowercased(), !raw.isEmpty else { return .read }
        let verb = raw.split(separator: ".").first.map(String.init) ?? raw
        switch verb {
        case "read", "find", "list", "search", "open", "view": return .read
        case "delete", "trash", "replace", "overwrite", "clear": return .destructive
        case "send", "submit", "post", "share", "invite", "publish", "run", "reply": return .outward
        case "settings", "setting": return .settings
        case "pay", "buy", "purchase", "order", "signin", "install": return .blocked
        default: return .localReversible
        }
    }

    /// The class a planner that gave none most likely meant.
    static func defaultClass(for effect: ToolEffect) -> ActionClass {
        switch effect {
        case .read: "read.local"
        case .localReversible: "write.local"
        case .destructive: "delete.trash"
        case .outward: "send.other"
        case .settings: "settings.change"
        case .blocked: "pay.other"
        }
    }
}
