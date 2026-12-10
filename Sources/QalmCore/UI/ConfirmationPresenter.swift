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
/// click (⌘Return too, except a destructive one: AppKit drops that key, which is the safe outcome). The detail is shown verbatim in a scrollable, read-only,
/// selectable text view. qalm is activated for the alert and the previously frontmost app is
/// reactivated afterwards.
@MainActor public final class ConfirmationPresenter: ConfirmationPresenting {
    public init() {}

    /// The alert, unshown. Buttons in order: Cancel (Return) and the confirm button (⌘Return,
    /// which AppKit removes for a destructive one). A button holding Return loses AppKit's
    /// automatic Esc, so `confirm` adds Esc with a key monitor (`escapeResponse`).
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

        if let detail = request.detail, !detail.isEmpty {
            alert.accessoryView = Self.detailView(detail)
        }
        return alert
    }

    /// Only the second button (the confirm button) confirms; Cancel and Esc do not.
    static func isConfirmed(_ response: NSApplication.ModalResponse) -> Bool {
        response == .alertSecondButtonReturn
    }

    /// What a key press does while the alert is up: Esc in the alert's own window answers Cancel;
    /// anything else is left alone (nil).
    static func escapeResponse(keyCode: UInt16, eventWindow: NSWindow?, alertWindow: NSWindow) -> NSApplication.ModalResponse? {
        guard keyCode == 53, eventWindow === alertWindow else { return nil }
        return .alertFirstButtonReturn
    }

    public func confirm(_ request: ConfirmationRequest) async -> Bool {
        let alert = Self.makeAlert(request)
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        alert.window.level = .modalPanel
        let alertWindow = alert.window
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode, window = event.window
            let handled = MainActor.assumeIsolated {
                guard let response = Self.escapeResponse(keyCode: code, eventWindow: window, alertWindow: alertWindow) else { return false }
                NSApp.stopModal(withCode: response)
                return true
            }
            return handled ? nil : event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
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
