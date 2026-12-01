import Foundation

/// "Shortcut Cheat Sheet" in the command bar (spec 2.7): typing `keys`, `shortcuts`, `help` or
/// `cheat` finds it. Registered by the app shell, which owns the panel; nothing for the empty query.
@MainActor public final class CheatSheetCommandProvider: CommandProvider {
    public let id = "shell.cheatSheet"
    /// The command bar's own feature: the row lives and dies with the bar.
    public let feature: FeatureID = .launcher
    private let open: @MainActor () -> Void
    /// The sheet's bound shortcut glyphs, drawn as the row's accessory (nil: no accessory). The
    /// shell sets it from the hotkey registry; asked per query, so it follows rebinding.
    public var shortcut: @MainActor () -> [String]? = { nil }

    public init(open: @escaping @MainActor () -> Void) {
        self.open = open
    }

    /// The row for `query`, or nil. Separate from `results(for:)` so it can be tested directly.
    public func item(for query: String) -> CommandItem? {
        guard let score = CheatSheet.score(query: query) else { return nil }
        let open = self.open
        return CommandItem(
            id: "\(id):open", title: CheatSheet.title, subtitle: "Every qalm shortcut on one screen",
            icon: .symbol("keyboard"), score: score,
            action: { context in
                context.host.hide()
                open()
                return .dismiss
            },
            accessory: shortcut().map { .shortcut($0) })
    }

    public func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let items = item(for: query.text).map { [$0] } ?? []
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}
