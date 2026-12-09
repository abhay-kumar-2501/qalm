import AppKit

public struct ConfirmationRequest: Sendable {
    public enum Style: Sendable { case destructive, outward, normal }
    public var title: String
    public var message: String
    public var detail: String?               // exact payload: file list, text to be written, etc.
    public var confirmTitle: String
    public var style: Style
    public init(title: String, message: String, detail: String? = nil,
                confirmTitle: String, style: Style) {
        self.title = title
        self.message = message
        self.detail = detail
        self.confirmTitle = confirmTitle
        self.style = style
    }
}

@MainActor public protocol ConfirmationPresenting: AnyObject {
    /// App-modal alert. Cancel is the default button; for .destructive and .outward,
    /// Return never confirms (click or ⌘Return only). Returns false if dismissed.
    func confirm(_ request: ConfirmationRequest) async -> Bool
}

/// `NSAlert`-based confirmation. Cancel answers Return and Esc; the confirm button answers a
/// click or ⌘Return, for every style. The detail is shown verbatim in a scrollable, read-only,
/// selectable text view. qalm is activated for the alert and the previously frontmost app is
/// reactivated afterwards.
@MainActor public final class ConfirmationPresenter: ConfirmationPresenting {
    public init() {}

    /// The alert, unshown. Buttons in order: Cancel (Return), the confirm button (⌘Return), and a
    /// hidden one that only owns Esc. A button holding Return loses AppKit's automatic Esc, so
    /// Esc needs a button of its own.
    static func makeAlert(_ request: ConfirmationRequest) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = request.title
        alert.informativeText = request.message
        alert.alertStyle = request.style == .destructive ? .critical : .warning

        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        cancel.keyEquivalentModifierMask = []
        let confirmButton = alert.addButton(withTitle: request.confirmTitle)
        confirmButton.keyEquivalent = "\r"
        confirmButton.keyEquivalentModifierMask = [.command]
        if request.style == .destructive { confirmButton.hasDestructiveAction = true }
        let escape = alert.addButton(withTitle: "Cancel")
        escape.keyEquivalent = "\u{1b}"
        escape.keyEquivalentModifierMask = []
        escape.isHidden = true

        if let detail = request.detail, !detail.isEmpty {
            alert.accessoryView = Self.detailView(detail)
        }
        return alert
    }

    /// Only the second button (the confirm button) confirms; Cancel and Esc do not.
    static func isConfirmed(_ response: NSApplication.ModalResponse) -> Bool {
        response == .alertSecondButtonReturn
    }

    public func confirm(_ request: ConfirmationRequest) async -> Bool {
        let alert = Self.makeAlert(request)
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        alert.window.level = .modalPanel
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current, !previous.isTerminated {
            previous.activate()
        }
        return Self.isConfirmed(response)
    }

    private static func detailView(_ text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.string = text
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        return scroll
    }
}
