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
/// the app the user came from gets focus back, or qalm steps back (deactivates, never hides, so
/// the Island and floating panels stay) when that app is gone. It follows app activations, so the
/// app it returns to is the last non-qalm app that was in front. Everything it touches is passed
/// in, so it can be tested without windows or apps.
@MainActor public final class FocusReturn {
    public static let shared: FocusReturn = {
        let focus = FocusReturn(
            ownPID: ProcessInfo.processInfo.processIdentifier,
            frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            isRunning: { NSRunningApplication(processIdentifier: $0).map { !$0.isTerminated } ?? false },
            isActive: { NSApp.isActive },
            activate: { pid in _ = NSRunningApplication(processIdentifier: pid)?.activate() },
            deactivate: { NSApp.deactivate() })
        // One observer for the life of the app; it only stores a process id.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { if let pid { focus.noteActivated(pid) } }
        }
        return focus
    }()

    private let ownPID: pid_t
    private let frontmost: @MainActor () -> pid_t?
    private let isRunning: @MainActor (pid_t) -> Bool
    private let isActive: @MainActor () -> Bool
    private let activate: @MainActor (pid_t) -> Void
    private let deactivate: @MainActor () -> Void
    private var previous: pid_t?

    public init(ownPID: pid_t, frontmost: @escaping @MainActor () -> pid_t?, isRunning: @escaping @MainActor (pid_t) -> Bool,
                isActive: @escaping @MainActor () -> Bool, activate: @escaping @MainActor (pid_t) -> Void,
                deactivate: @escaping @MainActor () -> Void) {
        self.ownPID = ownPID
        self.frontmost = frontmost
        self.isRunning = isRunning
        self.isActive = isActive
        self.activate = activate
        self.deactivate = deactivate
    }

    /// An app came to the front. Remembered unless it is qalm itself.
    public func noteActivated(_ pid: pid_t) {
        if pid != ownPID { previous = pid }
    }

    /// Call just before a qalm window brings qalm forward: the app in front now is the one the
    /// user came from (unless that is qalm itself).
    public func recordBeforeOpening() {
        if let front = frontmost() { noteActivated(front) }
    }

    /// Call as a qalm window closes. `otherWindowOpen`: another qalm window stays on screen, so
    /// nothing happens. Otherwise, and only if qalm is still the active app (the user did not
    /// already switch away), focus goes back to the remembered app, or qalm deactivates.
    public func windowClosed(otherWindowOpen: Bool) {
        guard !otherWindowOpen, isActive() else { return }
        if let previous, isRunning(previous) { activate(previous) } else { deactivate() }
    }
}
