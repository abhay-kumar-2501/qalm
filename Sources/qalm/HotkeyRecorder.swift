import AppKit
import QalmCore
import SwiftUI

/// Click to record: the next key press with modifiers becomes the shortcut. Esc cancels,
/// Delete clears the binding. The recorder only reports; the model decides whether it is accepted.
///
/// While it listens, `onRecordingChange(true)` lets the shell release qalm's own hotkeys, so a
/// combo qalm already uses reaches the recorder instead of firing its action. Recording ends
/// (and `onRecordingChange(false)` runs) on a key press, Esc, losing focus, the window losing
/// key, and the window closing.
struct HotkeyRecorder: NSViewRepresentable {
    var combo: KeyCombo?
    /// The shortcut's name, for VoiceOver ("Shortcut for Show command bar").
    var title: String
    var onCapture: (KeyCombo) -> Void
    var onClear: () -> Void
    var onRecordingChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> RecorderButton {
        RecorderButton()
    }

    func updateNSView(_ view: RecorderButton, context: Context) {
        view.combo = combo
        view.shortcutTitle = title
        view.onCapture = onCapture
        view.onClear = onClear
        view.onRecordingChange = onRecordingChange
        view.refreshTitle()
    }
}

final class RecorderButton: NSButton, EscapeConsuming {
    /// While listening, Esc cancels the recording instead of closing the window.
    var isConsumingEscape: Bool { recording }
    var combo: KeyCombo?
    var shortcutTitle = ""
    var onCapture: (KeyCombo) -> Void = { _ in }
    var onClear: () -> Void = {}
    var onRecordingChange: (Bool) -> Void = { _ in }
    private(set) var recording = false

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(beginRecording)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    func refreshTitle() {
        setAccessibilityLabel(shortcutTitle.isEmpty ? "Shortcut" : "Shortcut for \(shortcutTitle)")
        guard !recording else { return }
        title = combo?.displayString ?? "Not set"
        setAccessibilityValue(Self.spoken(combo))
    }

    /// The combo as VoiceOver says it: "Control Option Space", or "Not set".
    static func spoken(_ combo: KeyCombo?) -> String {
        guard let combo else { return "Not set" }
        return CheatSheet.keycaps(for: combo).map(ShortcutText.spoken).joined(separator: " ")
    }

    @objc private func beginRecording() {
        guard !recording else { return }
        // Focus first: another recorder that was listening ends (and resumes the hotkeys) before
        // this one starts, so the hotkeys stay released while this one listens.
        guard let window, window.makeFirstResponder(self) else { return }
        recording = true
        title = "Type shortcut…"
        setAccessibilityValue("Recording")
        onRecordingChange(true)
        announce("Recording. Type the new shortcut, or press Escape to cancel.")
    }

    /// Stops listening. Safe to call when not recording.
    func endRecording() {
        guard recording else { return }
        recording = false
        refreshTitle()
        onRecordingChange(false)
    }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return super.resignFirstResponder()
    }

    // The window losing key (another app or window in front) or going away ends the recording,
    // so a later key press is never taken as the shortcut and the hotkeys never stay released.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        if newWindow == nil { endRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
    }

    @objc private func windowDidResignKey(_ note: Notification) {
        endRecording()
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { return super.flagsChanged(with: event) }
        let held = ModifierSet(event.modifierFlags).displayString
        title = held.isEmpty ? "Type shortcut…" : held
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let candidate = KeyCombo(event: event)
        var report: (() -> Void)?
        if candidate.modifiers.isEmpty {
            switch candidate.keyCode {
            case KeyCode.escape: announce("Shortcut unchanged.")
            case KeyCode.delete, KeyCode.forwardDelete: report = { [onClear] in onClear() }
            default: NSSound.beep(); return          // a shortcut needs a modifier; keep recording
            }
        } else {
            report = { [onCapture] in onCapture(candidate) }
        }
        // Hotkeys come back before the model checks the combo, so the check sees them registered.
        endRecording()
        window?.makeFirstResponder(nil)
        report?()
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text])
    }
}
