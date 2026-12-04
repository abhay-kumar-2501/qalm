import ApplicationServices
import Carbon
import CoreGraphics

public enum SyntheticKeystroke: Sendable { case copy, paste, lockScreen }

@MainActor public protocol KeystrokePosting: AnyObject {
    /// CGEvent post to the session. Throws if Accessibility is not granted.
    func post(_ keystroke: SyntheticKeystroke) throws
}

public enum KeystrokeError: Error, Equatable, Sendable {
    case accessibilityNotGranted
    case eventCreationFailed
    /// Another app has turned on secure keyboard entry (a password field is focused). macOS hides
    /// keystrokes from everyone else then; qalm does not try to type into it.
    case secureInputActive
}

/// The only place qalm synthesises key events (rule C5): ⌘C, ⌘V and ⌃⌘Q, each only after an
/// explicit user action. The event goes to whichever app is frontmost and to its key window,
/// so hide qalm' own key panels first.
@MainActor public final class KeystrokePoster: KeystrokePosting {
    private let isSecureInput: @MainActor () -> Bool

    /// - Parameter isSecureInput: whether secure keyboard entry is on; tests replace it.
    public init(isSecureInput: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() }) {
        self.isSecureInput = isSecureInput
    }

    /// The key that types the shortcut's letter on the current keyboard layout, not a fixed QWERTY
    /// position: ⌘V on Dvorak is the "." key. Falls back to the US key code.
    public static func keyCode(for keystroke: SyntheticKeystroke) -> UInt32 {
        switch keystroke {
        case .copy: return KeyboardLayout.keyCode(forShortcut: "c", fallback: KeyCode.c)
        case .paste: return KeyboardLayout.keyCode(forShortcut: "v", fallback: KeyCode.v)
        case .lockScreen: return KeyboardLayout.keyCode(forShortcut: "q", fallback: KeyCode.q)
        }
    }

    public func post(_ keystroke: SyntheticKeystroke) throws {
        // A paste into a password field would be swallowed or land in the wrong place. Post nothing
        // and let the caller say the text is on the clipboard.
        if keystroke == .paste, isSecureInput() { throw KeystrokeError.secureInputActive }
        guard AXIsProcessTrusted() else { throw KeystrokeError.accessibilityNotGranted }
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        switch keystroke {
        case .copy: flags = .maskCommand
        case .paste: flags = .maskCommand
        case .lockScreen: flags = [.maskCommand, .maskControl]
        }
        keyCode = CGKeyCode(Self.keyCode(for: keystroke))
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
