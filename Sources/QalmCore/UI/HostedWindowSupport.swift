import AppKit

/// A responder that is using Esc for something of its own (a shortcut recorder that is listening).
@MainActor public protocol EscapeConsuming {
    var isConsumingEscape: Bool { get }
}

/// The titled windows qalm opens (Settings, Welcome, What's new, Diagnostics): Esc closes them,
/// like the close button, except while something else is using Esc.
@MainActor open class EscapeClosableWindow: NSWindow {
    /// False while a sheet is up, a shortcut recorder is listening, or a text field is being edited.
    public var canCloseOnEscape: Bool {
        if attachedSheet != nil { return false }
        if let consumer = firstResponder as? any EscapeConsuming, consumer.isConsumingEscape { return false }
        if let text = firstResponder as? NSTextView, text.isFieldEditor || text.isEditable { return false }
        return true
    }

    open override func cancelOperation(_ sender: Any?) {
        if canCloseOnEscape { performClose(sender) } else { super.cancelOperation(sender) }
    }
}

/// Closing the last qalm window should not leave qalm as the active app with nothing to show:
/// the app that was in front before qalm came forward gets focus back, or qalm hides when that
/// app is gone. Everything it touches is passed in, so it can be tested without windows or apps.
@MainActor public final class FocusReturn {
    public static let shared = FocusReturn(
        ownPID: ProcessInfo.processInfo.processIdentifier,
        frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        isRunning: { NSRunningApplication(processIdentifier: $0).map { !$0.isTerminated } ?? false },
        isActive: { NSApp.isActive },
        activate: { pid in _ = NSRunningApplication(processIdentifier: pid)?.activate() },
        hide: { NSApp.hide(nil) })

    private let ownPID: pid_t
    private let frontmost: @MainActor () -> pid_t?
    private let isRunning: @MainActor (pid_t) -> Bool
    private let isActive: @MainActor () -> Bool
    private let activate: @MainActor (pid_t) -> Void
    private let hide: @MainActor () -> Void
    private var previous: pid_t?

    public init(ownPID: pid_t, frontmost: @escaping @MainActor () -> pid_t?, isRunning: @escaping @MainActor (pid_t) -> Bool,
                isActive: @escaping @MainActor () -> Bool, activate: @escaping @MainActor (pid_t) -> Void,
                hide: @escaping @MainActor () -> Void) {
        self.ownPID = ownPID
        self.frontmost = frontmost
        self.isRunning = isRunning
        self.isActive = isActive
        self.activate = activate
        self.hide = hide
    }

    /// Call just before a qalm window brings qalm forward. Remembers the app in front, unless
    /// that is qalm itself (another qalm window is already open).
    public func recordBeforeOpening() {
        guard let front = frontmost(), front != ownPID else { return }
        previous = front
    }

    /// Call as a qalm window closes. `otherWindowOpen`: another qalm window stays on screen, so
    /// nothing happens. Otherwise, and only if qalm is still the active app (the user did not
    /// already switch away), focus goes back to the remembered app, or qalm hides.
    public func windowClosed(otherWindowOpen: Bool) {
        guard !otherWindowOpen else { return }
        let target = previous
        previous = nil
        guard isActive() else { return }
        if let target, isRunning(target) { activate(target) } else { hide() }
    }
}
