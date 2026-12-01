import AppKit
import QalmCore

/// Command-bar rows for the system commands. Checks `control.system.enabled` on every query, so
/// switching the sub-feature off removes its rows at once.
@MainActor final class SystemProvider: CommandProvider {
    let id = "control.system"
    let feature = FeatureID.control
    private let actions: SystemActions
    private let isEnabled: @MainActor () -> Bool

    init(actions: SystemActions, isEnabled: @escaping @MainActor () -> Bool = { true }) {
        self.actions = actions
        self.isEnabled = isEnabled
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
                })
        })
    }
}
