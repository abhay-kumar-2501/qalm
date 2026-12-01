import AppKit
import QalmCore

/// What the command bar rows ask the feature to do. The feature checks Accessibility, beeps on a
/// refusal and posts the activity, exactly as for the hotkeys.
@MainActor protocol WindowCommandPerforming: AnyObject {
    /// Snaps or restores the focused window of the app with `targetPID` (nil: the frontmost app).
    func performWindowCommand(_ command: WindowCommand, targetPID: pid_t?)
    func applyLayout(named name: String)
    /// Records the windows on screen, asks for a name, saves.
    func saveLayoutInteractively() async
}

/// Section 2.6 and 10.19: "Window: Top Left Quarter" and the other placements, Restore, "Save
/// Window Layout…" and one "Layout: <name>" row per saved layout. The rows act on
/// `CommandContext.targetApp` (the command bar never activates qalm). Nothing for the empty query.
@MainActor final class WindowCommandsProvider: CommandProvider {
    let id = "windows.commands"
    let feature = FeatureID.windows

    static let restoreHotkeyID: HotkeyID = "windows.restore"
    static let noShortcut = "no shortcut"

    private let hotkeys: any HotkeyRegistering
    private let store: WindowLayoutStore
    private weak var performer: (any WindowCommandPerforming)?

    init(hotkeys: any HotkeyRegistering, store: WindowLayoutStore, performer: any WindowCommandPerforming) {
        self.hotkeys = hotkeys
        self.store = store
        self.performer = performer
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = text.isEmpty ? [] : self.items(matching: text)
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }

    /// The rows whose title fuzzy-matches `text`, in declaration order.
    func items(matching text: String) -> [CommandItem] {
        var items: [CommandItem] = []
        func add(_ key: String, _ title: String, alternates: [String] = [], subtitle: String,
                 symbol: String, action: @escaping CommandAction) {
            let best = ([title] + alternates).compactMap { FuzzyMatcher.score(query: text, candidate: $0)?.score }.max()
            guard let fuzzy = best else { return }
            items.append(CommandItem(id: "\(id):\(key)", title: title, subtitle: subtitle, icon: .symbol(symbol),
                                     score: Self.score(fuzzy: fuzzy), action: action))
        }

        for action in SnapAction.allCases {
            add(action.rawValue, "Window: \(action.title)", alternates: [action.title],
                subtitle: shortcut(for: action.hotkeyID), symbol: action.symbol) { [weak self] context in
                self?.performer?.performWindowCommand(.snap(action), targetPID: context.targetApp?.processIdentifier)
                return .dismiss
            }
        }
        add("restore", "Window: Restore", alternates: ["Restore"],
            subtitle: shortcut(for: Self.restoreHotkeyID), symbol: "arrow.uturn.backward.square") { [weak self] context in
            self?.performer?.performWindowCommand(.restore, targetPID: context.targetApp?.processIdentifier)
            return .dismiss
        }
        add("saveLayout", "Save Window Layout…", alternates: ["Window: Save Layout"],
            subtitle: "Record where every open window is", symbol: "square.and.arrow.down") { [weak self] _ in
            await self?.performer?.saveLayoutInteractively()
            return .dismiss
        }
        for layout in store.layouts {
            let name = layout.name
            let count = layout.windows.count
            add("layout:\(name)", "Layout: \(name)",
                subtitle: "\(count) \(count == 1 ? "window" : "windows") in \(layout.appCount) "
                    + "\(layout.appCount == 1 ? "app" : "apps")",
                symbol: "rectangle.3.group") { [weak self] _ in
                self?.performer?.applyLayout(named: name)
                return .dismiss
            }
        }
        return items
    }

    /// `0.5 + 0.4 x fuzzy` (spec 2.6).
    static func score(fuzzy: Double) -> Double { 0.5 + 0.4 * fuzzy }

    /// The key bound to `id` now, or "no shortcut". A conflicted or disabled binding does not fire,
    /// so it is not shown as a way to run the command.
    func shortcut(for id: HotkeyID) -> String {
        switch hotkeys.state(of: id) {
        case .active(let combo), .suspended(let combo): return combo.displayString
        case .unbound, .featureDisabled, .conflict: return Self.noShortcut
        }
    }
}

extension SnapAction {
    /// SF Symbol for the command bar row.
    var symbol: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleading.filled"
        case .topRight: return "rectangle.inset.toptrailing.filled"
        case .bottomLeft: return "rectangle.inset.bottomleading.filled"
        case .bottomRight: return "rectangle.inset.bottomtrailing.filled"
        case .firstThird, .centerThird, .lastThird: return "rectangle.split.3x1"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .center: return "rectangle.center.inset.filled"
        case .nextDisplay, .previousDisplay: return "display"
        }
    }
}
