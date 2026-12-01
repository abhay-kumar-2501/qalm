import AppKit

/// The command bar window: a non-activating, floating panel that can become key, joins all
/// Spaces and full-screen apps, and closes on Esc or when it loses key status.
@MainActor public final class CommandBarPanel: FloatingPanel {
    /// Gets every keyDown before normal dispatch; return true to consume it. Used for
    /// ↑ ↓ Return ⌘Return ⌘1-9 ⌘K Esc while the search field has focus.
    var keyHandler: ((NSEvent) -> Bool)?

    public static let width: CGFloat = 680

    public init() {
        super.init(size: NSSize(width: Self.width, height: CommandBarLayout.fieldHeight))
        isMovableByWindowBackground = false
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return }
        super.sendEvent(event)
    }
}

enum CommandBarLayout {
    static let fieldHeight: CGFloat = 56
    static let rowHeight: CGFloat = 44
    static let listPadding: CGFloat = 6
    static let footerHeight: CGFloat = 30
}
