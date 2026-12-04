import AppKit
import ApplicationServices
import QalmCore

/// The text the user selected in another app, and how to replace it.
struct CapturedSelection {
    enum Source: Equatable { case accessibility, copyFallback, clipboard }
    var text: String
    var source: Source
    /// The focused element the text came from, when read through Accessibility.
    var element: AXUIElement?
    var targetApp: NSRunningApplication?
}

enum SelectionFailure: Error, Equatable {
    case accessibilityNotGranted
    /// AX gave nothing and the ⌘C fallback is off.
    case nothingSelectedFallbackOff
    /// AX gave nothing and the ⌘C fallback did not produce text.
    case fallbackFailed(String)
}

@MainActor enum SelectionReader {
    /// Reads `kAXSelectedTextAttribute` from the system-wide focused element; if that fails and
    /// `copyFallback` is on, tries ⌘C with the pasteboard snapshotted and restored.
    static func capture(copyFallback: Bool, context: AppContext) async -> Result<CapturedSelection, SelectionFailure> {
        let app = NSWorkspace.shared.frontmostApplication
        guard AXIsProcessTrusted() else { return .failure(.accessibilityNotGranted) }
        if let (text, element) = readAX(), !text.isEmpty {
            return .success(CapturedSelection(text: text, source: .accessibility, element: element, targetApp: app))
        }
        guard copyFallback else { return .failure(.nothingSelectedFallbackOff) }
        switch await CopyFallback.run(context: context) {
        case .success(let text):
            return .success(CapturedSelection(text: text, source: .copyFallback, element: focusedElement(), targetApp: app))
        case .failure(let reason):
            return .failure(.fallbackFailed(reason.message))
        }
    }

    static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func readAX() -> (String, AXUIElement)? {
        guard let element = focusedElement() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String else { return nil }
        return (text, element)
    }

    /// Current clipboard text, read without writing (the change count does not move).
    static func clipboardText() -> String? {
        let pasteboard = NSPasteboard.general
        let types = (pasteboard.types ?? []).map(\.rawValue)
        if PasteboardPrivacy.declaresBlockedType(types) { return nil }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return nil }
        return text
    }

    enum ReplaceResult: Equatable { case replacedInPlace, pasted, failed(String) }

    /// Sets `kAXSelectedTextAttribute` when it is settable; otherwise pastes through `PasteBack`
    /// (which waits for the target app, posts ⌘V, puts the user's clipboard back, and shows a
    /// notice when it could not paste). Call only from a user click, after qalm's panel has been
    /// closed so the target app's window is key again.
    static func replace(_ selection: CapturedSelection, with text: String, context: AppContext,
                        pasteBack: PasteBack? = nil) async -> ReplaceResult {
        if let element = selection.element {
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
               settable.boolValue,
               AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                return .replacedInPlace
            }
        }
        let paster = pasteBack ?? context.pasteBack
        switch await paster.paste(.text(text), into: selection.targetApp?.processIdentifier, what: "The result") {
        case .pasted: return .pasted
        case .needsAccessibility: return .failed("The result is on the clipboard. Grant Accessibility to paste it automatically.")
        case .targetNotFrontmost, .keystrokeFailed: return .failed("The result is on the clipboard; paste it with ⌘V.")
        case .secureField: return .failed("The result is on the clipboard. A password field is open, so paste it yourself with ⌘V.")
        case .clipboardChanged: return .failed("Something else was copied first, so the result was not pasted.")
        }
    }
}

/// The ⌘C selection fallback (`claude.copyFallback`, default off). Snapshots every item and type
/// on the general pasteboard, posts ⌘C, waits up to 300 ms, reads the string, then restores the
/// snapshot and marks the restore as qalm' own write. Clipboard recording is suspended throughout.
@MainActor enum CopyFallback {
    static let maxSnapshotBytes = PasteboardSnapshot.maxBytes

    enum Failure: Error, Equatable {
        case tooLarge, filePromise, accessibilityNotGranted, noChange, noText
        var message: String {
            switch self {
            case .tooLarge: return "The clipboard holds more than 20 MB, so the copy fallback was skipped."
            case .filePromise: return "The clipboard holds file promises, so the copy fallback was skipped."
            case .accessibilityNotGranted: return "Accessibility permission is needed to copy the selection."
            case .noChange: return "Copying the selection did not work in this app."
            case .noText: return "The copied selection contains no text."
            }
        }
    }

    static func snapshot(_ pasteboard: NSPasteboard) -> Result<PasteboardSnapshot, Failure> {
        switch PasteboardSnapshot.capture(pasteboard, maxBytes: maxSnapshotBytes) {
        case .success(let snapshot): return .success(snapshot)
        case .failure(.tooLarge): return .failure(.tooLarge)
        case .failure(.filePromise): return .failure(.filePromise)
        }
    }

    static func run(context: AppContext, pasteboard: NSPasteboard = .general) async -> Result<String, Failure> {
        let token = context.pasteboardGuard.suspendRecording()
        defer { token.cancel() }
        let saved: PasteboardSnapshot
        switch snapshot(pasteboard) {
        case .success(let s): saved = s
        case .failure(let f): return .failure(f)
        }
        let before = pasteboard.changeCount
        do { try context.keystrokes.post(.copy) } catch { return .failure(.accessibilityNotGranted) }
        let deadline = ContinuousClock.now + .milliseconds(300)
        while pasteboard.changeCount == before, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard pasteboard.changeCount != before else { return .failure(.noChange) }
        let text = pasteboard.string(forType: .string)
        saved.restore(to: pasteboard, guard: context.pasteboardGuard)
        guard let text, !text.isEmpty else { return .failure(.noText) }
        return .success(text)
    }
}
