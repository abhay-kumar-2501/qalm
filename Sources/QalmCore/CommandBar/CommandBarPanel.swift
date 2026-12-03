import AppKit

/// The command bar window: a non-activating, floating panel that can become key, joins all
/// Spaces and full-screen apps, and closes on Esc or when it loses key status.
///
/// Keys are read only here, in our own key window (`sendEvent`), never globally: `keyDown`
/// goes to `keyHandler`, and `flagsChanged` (⌘ held → `⌘n` badges) to `flagsHandler`.
@MainActor public final class CommandBarPanel: FloatingPanel {
    /// Gets every keyDown before normal dispatch; return true to consume it.
    var keyHandler: ((NSEvent) -> Bool)?
    /// Gets ⌘-key equivalents before the main menu; true only for a concrete bar action.
    var keyEquivalentHandler: ((NSEvent) -> Bool)?
    /// Gets the modifier flags whenever they change while the panel is key.
    var flagsHandler: ((NSEvent.ModifierFlags) -> Void)?

    public static let width: CGFloat = CommandBarLayout.width

    public init() {
        super.init(size: NSSize(width: Self.width, height: CommandBarLayout.fieldHeight + CommandBarLayout.actionBarHeight))
        isMovableByWindowBackground = false
    }

    public override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            // While an input method composes, keys go straight to it (Return commits the
            // candidate instead of running the top result).
            if let keyHandler, !Self.isComposing(firstResponder), keyHandler(event) { return }
        case .flagsChanged:
            flagsHandler?(event.modifierFlags)
        default:
            break
        }
        super.sendEvent(event)
    }

    /// AppKit offers ⌘-keys to the main menu (Edit, Window…) before `sendEvent` sees them as a
    /// keyDown. While the bar is key, its own ⌘-keys (⌘1…⌘9, ⌘K, ⌘Y, ⌘↩, ⌘⌫, ⌘C with nothing
    /// selected) go to `keyEquivalentHandler` first, which claims only concrete actions. Everything
    /// else (⌘Q, ⌘W, ⌘, and text editing: ⌘C with a selection, ⌘V, ⌘X, ⌘A, ⌘Z) falls through
    /// to the menu and the field editor as usual, even while the ⌘K panel or a control has focus.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.type == .keyDown, event.modifierFlags.contains(.command),
           !Self.isComposing(firstResponder), let keyEquivalentHandler, keyEquivalentHandler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// True while the responder (the field editor) holds marked text from an input method.
    static func isComposing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    public override func resignKey() {
        super.resignKey()
        flagsHandler?([])
    }
}
