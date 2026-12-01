import AppKit
import ApplicationServices
import QalmCore

// Detection for the one Claude key, `claude.invoke` (spec 2.5). On the key press, within 150 ms:
// read the focused element's selected text through Accessibility and open the selection popover
// when there is some, chat otherwise. The ⌘C copy fallback is never used here: posting ⌘C on
// every press would touch the pasteboard (C6).

/// What reading the focused element produced.
enum FocusedElementSnapshot: Equatable, Sendable {
    /// Accessibility is not granted (the selection path needs it; chat does not).
    case noPermission
    /// The system-wide element had no focused element, or the call errored or timed out.
    case unavailable
    /// `subrole` is the focused element's `AXSubrole`; `selectedText` is nil when the attribute
    /// could not be read. A secure field's text is never read.
    case element(subrole: String?, selectedText: String?)
}

/// The seam `classify` runs over, so detection is tested without a screen or a permission.
@MainActor protocol FocusedElementReading {
    func readFocusedElement() -> FocusedElementSnapshot
}

/// Why `claude.invoke` opened chat rather than the popover.
enum ChatReason: Equatable, Sendable {
    case noPermission
    /// Timeout, error, or no focused element.
    case unavailable
    case secureField
    /// There is a focused element but nothing selected, or the app does not expose its selection.
    case noSelection

    /// Whether the chat panel offers the "Use selected text" chip (2.5). Not after a secure field,
    /// where nothing may be read; in every other case the explicit v1 path is still worth offering.
    var offersSelectionChip: Bool { self != .secureField }
}

enum SelectionDetection: Equatable, Sendable {
    case selection(String)
    case chat(ChatReason)
}

enum SelectionProbe {
    static let secureSubrole = "AXSecureTextField"
    /// The whole detection must finish within this budget (seconds).
    static let budget: Double = 0.15

    /// The order of 2.5: no permission, then timeout or error, then secure field, then the text.
    /// A selection that is empty or only whitespace and newlines is no selection.
    @MainActor static func classify(_ reader: some FocusedElementReading) -> SelectionDetection {
        switch reader.readFocusedElement() {
        case .noPermission:
            return .chat(.noPermission)
        case .unavailable:
            return .chat(.unavailable)
        case .element(let subrole, let selectedText):
            if subrole == secureSubrole { return .chat(.secureField) }
            guard let text = selectedText,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .chat(.noSelection) }
            return .selection(text)
        }
    }
}

/// The live reader: `kAXFocusedUIElementAttribute` from the system-wide element with a 0.15 s
/// messaging timeout, then `AXSubrole`, then `kAXSelectedTextAttribute` with whatever is left of
/// the budget. Keeps the element so the popover can replace the text in place.
@MainActor final class AXFocusedElementReader: FocusedElementReading {
    private(set) var element: AXUIElement?
    private let trusted: () -> Bool

    init(trusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.trusted = trusted
    }

    func readFocusedElement() -> FocusedElementSnapshot {
        element = nil
        guard trusted() else { return .noPermission }
        let start = ContinuousClock.now
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Float(SelectionProbe.budget))
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unavailable }
        let focused = value as! AXUIElement
        element = focused

        func remaining() -> Float {
            let elapsed = ContinuousClock.now - start
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            return Float(max(0.02, SelectionProbe.budget - seconds))
        }
        AXUIElementSetMessagingTimeout(focused, remaining())
        var subroleValue: CFTypeRef?
        let subrole = AXUIElementCopyAttributeValue(focused, kAXSubroleAttribute as CFString, &subroleValue) == .success
            ? subroleValue as? String : nil
        if subrole == SelectionProbe.secureSubrole { return .element(subrole: subrole, selectedText: nil) }

        AXUIElementSetMessagingTimeout(focused, remaining())
        var textValue: CFTypeRef?
        let text = AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &textValue) == .success
            ? textValue as? String : nil
        return .element(subrole: subrole, selectedText: text)
    }
}

/// A quoted block for "Open in chat" and the chat's "Use selected text".
enum QuotedBlock {
    /// Every line prefixed with `> `, a trailing blank line so typing continues below the quote.
    static func make(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n") + "\n\n"
    }
}
