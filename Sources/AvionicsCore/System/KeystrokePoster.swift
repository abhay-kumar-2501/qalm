import ApplicationServices
import CoreGraphics

public enum SyntheticKeystroke: Sendable { case copy, paste, lockScreen }

@MainActor public protocol KeystrokePosting: AnyObject {
    /// CGEvent post to the session. Throws if Accessibility is not granted.
    func post(_ keystroke: SyntheticKeystroke) throws
}

public enum KeystrokeError: Error, Equatable, Sendable {
    case accessibilityNotGranted
    case eventCreationFailed
}

/// The only place Avionics synthesises key events (rule C5): ⌘C, ⌘V and ⌃⌘Q, each only after an
/// explicit user action. The event goes to whichever app is frontmost and to its key window,
/// so hide Avionics' own key panels first.
@MainActor public final class KeystrokePoster: KeystrokePosting {
    public init() {}

    public func post(_ keystroke: SyntheticKeystroke) throws {
        guard AXIsProcessTrusted() else { throw KeystrokeError.accessibilityNotGranted }
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        switch keystroke {
        case .copy: keyCode = CGKeyCode(KeyCode.c); flags = .maskCommand
        case .paste: keyCode = CGKeyCode(KeyCode.v); flags = .maskCommand
        case .lockScreen: keyCode = CGKeyCode(KeyCode.q); flags = [.maskCommand, .maskControl]
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw KeystrokeError.eventCreationFailed
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
