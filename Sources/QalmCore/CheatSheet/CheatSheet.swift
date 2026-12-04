import Foundation

/// The shortcut cheat sheet (spec 2.7): what the panel, onboarding step 5 and the v2 notice show,
/// generated from `HotkeyRegistering.all` so it is never stale. Pure; the shell draws it.
///
/// There is no "hold ⌃⌥" trigger: nothing watches modifiers outside qalm's windows (C5). The
/// sheet opens from the command bar, the menu bar menu, Settings > Shortcuts and the
/// `shell.cheatSheet` hotkey (no default binding).
public struct CheatSheet: Equatable, Sendable {
    /// One hotkey on the sheet.
    public struct Row: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            case active
            /// Released to the frontmost app (exclusion list or per-hotkey pass-through).
            case suspended
            case featureOff
            /// Not registered; the reason is the conflict's one-line message.
            case conflict(String)
        }

        public let id: HotkeyID
        public let title: String
        public let feature: FeatureID
        /// The combo the hotkey has now; nil when it has none.
        public let combo: KeyCombo?
        public let status: Status
        /// What-changed mode only: the v1 default, when it differs from `combo`.
        public let previous: KeyCombo?

        /// How to open it without a key (see `CheatSheet.howToOpen`).
        public let howToOpen: String

        public init(id: HotkeyID, title: String, feature: FeatureID, combo: KeyCombo?, status: Status,
                    previous: KeyCombo? = nil, commandBar: Bool = true) {
            self.howToOpen = CheatSheet.howToOpen(id: id, commandBar: commandBar)
            self.id = id
            self.title = title
            self.feature = feature
            self.combo = combo
            self.status = status
            self.previous = previous
        }

        /// The combo as separate keycap labels: `["⌃", "⌥", "Space"]`.
        public var keycaps: [String] { combo.map(CheatSheet.keycaps(for:)) ?? [] }

        public var isConflict: Bool {
            if case .conflict = status { return true }
            return false
        }
    }

    /// Hotkeys that ship without a key, and the word to type in the command bar for each. A test
    /// per feature checks that the feature's own command provider answers to its word.
    static let commandBarWords: [String: String] = [
        "time.panel": "plan",
        "capture.ocr": "ocr",
        "capture.colorPicker": "color",
        "capture.snippets": "snippets",
        "control.keepAwake": "keep awake",
        "control.micMute": "mute mic",
        "control.audioOutput": "audio",
        "control.dim": "dim",
        "control.panel": "control",
        "claude.chat": "claude",
        "windows.restore": "restore",
        "windows.picker": "arrange",
        "telemetry.networkTest": "network test",
        "telemetry.specCard": "spec card",
        "shell.cheatSheet": "keys",
        "scale.toggle": "scale",
    ]

    /// Hotkeys with no command bar word, and what to do instead.
    static let otherWays: [String: String] = [
        "claude.selection": "Select text in any app, then use the Claude shortcut",
    ]

    /// The command bar word for a hotkey, if it has one.
    public static func commandBarWord(for id: HotkeyID) -> String? {
        commandBarWords[id.rawValue] ?? (id.rawValue.hasPrefix("windows.") ? "window" : nil)
    }

    /// "Command Bar → type 'color'", or, with the Launcher off, the menu bar menu (every running
    /// feature has an item there).
    public static func howToOpen(id: HotkeyID, commandBar: Bool = true) -> String {
        if let other = otherWays[id.rawValue] { return other }
        guard commandBar else { return "Open from the menu bar" }
        // Every window placement is a "Window: ..." row.
        let word = commandBarWords[id.rawValue] ?? (id.rawValue.hasPrefix("windows.") ? "window" : nil)
        guard let word else { return "Open from the menu bar" }
        return "Command Bar → type '\(word)'"
    }

    /// Every hotkey with a combo, in declaration order.
    public var bound: [Row]
    /// Hotkeys without a combo: "No shortcut, find in the command bar".
    public var unbound: [Row]

    public init(bound: [Row], unbound: [Row]) {
        self.bound = bound
        self.unbound = unbound
    }

    /// The title of the command bar row and the panel.
    public static let title = "Shortcut Cheat Sheet"
    /// Typed in the command bar, a prefix of one of these finds the sheet (spec 2.7).
    public static let keywords = ["keys", "shortcuts", "help", "cheat"]
    /// Score for a prefix match (spec 2.7).
    public static let prefixScore = 0.95
    /// The one prefix to learn (spec 2.1).
    public static let prefix: ModifierSet = [.control, .option]
    /// The hotkey ID of the sheet itself (spec 2.1; no default binding).
    public static let hotkeyID: HotkeyID = "shell.cheatSheet"
    /// The four snap targets drawn as miniature screens in the arrow cluster, left, up, right, down.
    public static let snapTargets: [HotkeyID] = ["windows.leftHalf", "windows.topHalf", "windows.rightHalf", "windows.bottomHalf"]

    /// Builds the sheet from the registry. With `v1Defaults` (the v2 notice), each row whose v1
    /// default differs from its combo now carries it as `previous`.
    public static func make(_ all: [(descriptor: HotkeyDescriptor, state: HotkeyState)],
                            v1Defaults: [String: KeyCombo]? = nil) -> CheatSheet {
        var bound: [Row] = []
        var unbound: [Row] = []
        var commandBar = true
        if let launcher = all.first(where: { $0.descriptor.id == "launcher.toggle" }) {
            if case .featureDisabled = launcher.state { commandBar = false }
        }
        for (descriptor, state) in all {
            let status: Row.Status
            switch state {
            case .active: status = .active
            case .unbound: status = .active
            case .suspended: status = .suspended
            case .featureDisabled: status = .featureOff
            case .conflict(_, let conflict):
                status = .conflict(conflict.explanation(titleOf: { id in all.first { $0.descriptor.id == id }?.descriptor.title }))
            }
            let combo = state.combo
            var previous: KeyCombo?
            if let old = v1Defaults?[descriptor.id.rawValue], old != combo { previous = old }
            let row = Row(id: descriptor.id, title: descriptor.title, feature: descriptor.feature,
                          combo: combo, status: status, previous: previous, commandBar: commandBar)
            if combo == nil { unbound.append(row) } else { bound.append(row) }
        }
        return CheatSheet(bound: bound, unbound: unbound)
    }

    /// Rows whose key changed since v1, in sheet order: `previous` → `combo` (nil: lost its key).
    public var changes: [Row] { (bound + unbound).filter { $0.previous != nil } }

    /// Rows that had a v1 key and have none now.
    public var lostTheirKey: [Row] { unbound.filter { $0.previous != nil } }

    public var conflictCount: Int { bound.filter(\.isConflict).count }

    /// The row bound to a hotkey ID, if any.
    public func row(_ id: HotkeyID) -> Row? { (bound + unbound).first { $0.id == id } }

    // MARK: Keys

    /// Key order of the ⌃⌥ strip (spec 2.7): Space A V Tab D S P ← → ↑ ↓ ⏎ C.
    static let stripOrder = ["Space", "A", "V", "Tab", "D", "S", "P", "←", "→", "↑", "↓", "⏎", "C"]

    /// A combo as keycap labels, modifiers first in macOS order (⌃ ⌥ ⇧ ⌘); Return is `⏎`.
    public static func keycaps(for combo: KeyCombo) -> [String] {
        var caps: [String] = []
        if combo.modifiers.contains(.control) { caps.append("⌃") }
        if combo.modifiers.contains(.option) { caps.append("⌥") }
        if combo.modifiers.contains(.shift) { caps.append("⇧") }
        if combo.modifiers.contains(.command) { caps.append("⌘") }
        caps.append(keyName(combo.keyCode))
        return caps
    }

    static func keyName(_ code: UInt32) -> String {
        code == KeyCode.returnKey ? "⏎" : (KeyCode.name(for: code) ?? "Key\(code)")
    }

    /// The keys after `⌃⌥ +` in the command bar's empty-query footer: every active hotkey on the
    /// ⌃⌥ prefix (⇧ variants fold into their key), once each, in the spec's order, then any
    /// others in declaration order.
    public static func prefixKeys(_ all: [(descriptor: HotkeyDescriptor, state: HotkeyState)]) -> [String] {
        var keys: [String] = []
        for (_, state) in all {
            guard case .active(let combo) = state,
                  combo.modifiers.subtracting(.shift) == prefix else { continue }
            let name = keyName(combo.keyCode)
            if !keys.contains(name) { keys.append(name) }
        }
        let known = stripOrder.filter(keys.contains)
        return known + keys.filter { !stripOrder.contains($0) }
    }

    // MARK: Command bar

    /// The command bar score for `query` (spec 2.7): 0.95 when the query (two characters or more)
    /// is a prefix of a keyword or of the title, or starts with a keyword; a fuzzy title match
    /// scores 0.5 + 0.4 × fuzzy; nil for the empty query and for no match.
    public static func score(query: String) -> Double? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        if q.count >= 2 {
            let candidates = keywords + [title.lowercased(), "cheat sheet"]
            if candidates.contains(where: { $0.hasPrefix(q) }) { return prefixScore }
            if keywords.contains(where: { q.hasPrefix($0 + " ") }) { return prefixScore }
        }
        guard let fuzzy = FuzzyMatcher.score(query: q, candidate: title)?.score else { return nil }
        return 0.5 + 0.4 * min(max(fuzzy, 0), 1)
    }
}
