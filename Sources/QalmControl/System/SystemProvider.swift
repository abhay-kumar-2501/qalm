import AppKit
import QalmCore

/// The system's current appearance, read from `NSApp.effectiveAppearance` (no setting read).
@MainActor func systemIsDarkMode() -> Bool {
    NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
}

/// Command-bar rows for the system commands. Checks `control.system.enabled` on every query, so
/// switching the sub-feature off removes its rows at once.
@MainActor final class SystemProvider: CommandProvider {
    let id = "control.system"
    let feature = FeatureID.control
    private let actions: SystemActions
    private let isEnabled: @MainActor () -> Bool
    private let isDarkMode: @MainActor () -> Bool

    init(actions: SystemActions, isEnabled: @escaping @MainActor () -> Bool = { true },
         isDarkMode: @escaping @MainActor () -> Bool = systemIsDarkMode) {
        self.actions = actions
        self.isEnabled = isEnabled
        self.isDarkMode = isDarkMode
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        // `?` starts a launcher live query; system rows would only be noise there.
        guard isEnabled(), !text.isEmpty, !text.hasPrefix("?") else { return singleSnapshot([]) }
        let actions = actions
        var scored: [(SystemAction, Double)] = []
        for action in SystemAction.allCases {
            if let score = action.score(for: text) { scored.append((action, score)) }
        }
        scored.sort { $0.1 > $1.1 }
        return singleSnapshot(scored.map { action, score in
            CommandItem(
                id: "\(id):\(action.rawValue)",
                title: action.title,
                subtitle: action.subtitle,
                icon: .symbol(action.symbol),
                score: score,
                action: { context in
                    await actions.run(action, host: context.host)
                    return .dismiss
                },
                accessory: action == .toggleDarkMode ? .toggle(isDarkMode()) : nil)
        })
    }
}
