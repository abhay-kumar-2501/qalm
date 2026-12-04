import AppKit
import QalmCore
import SwiftUI

/// Click to record: the next key press with modifiers becomes the shortcut. Esc cancels,
/// Delete clears the binding. The recorder only reports; the model decides whether it is accepted.
struct HotkeyRecorder: NSViewRepresentable {
    var combo: KeyCombo?
    var onCapture: (KeyCombo) -> Void
    var onClear: () -> Void

    func makeNSView(context: Context) -> RecorderButton {
        RecorderButton()
    }

    func updateNSView(_ view: RecorderButton, context: Context) {
        view.combo = combo
        view.onCapture = onCapture
        view.onClear = onClear
        view.refreshTitle()
    }
}

final class RecorderButton: NSButton, EscapeConsuming {
    /// While listening, Esc cancels the recording instead of closing the window.
    var isConsumingEscape: Bool { recording }
    var combo: KeyCombo?
    var onCapture: (KeyCombo) -> Void = { _ in }
    var onClear: () -> Void = {}
    private var recording = false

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
        guard !recording else { return }
        title = combo?.displayString ?? "Not set"
    }

    @objc private func beginRecording() {
        recording = true
        title = "Type shortcut…"
        window?.makeFirstResponder(self)
    }

    private func endRecording() {
        recording = false
        refreshTitle()
    }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return super.resignFirstResponder()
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
        if candidate.modifiers.isEmpty {
            switch candidate.keyCode {
            case KeyCode.escape: break
            case KeyCode.delete, KeyCode.forwardDelete: onClear()
            default: NSSound.beep(); return          // a shortcut needs a modifier; keep recording
            }
        } else {
            onCapture(candidate)
        }
        endRecording()
        window?.makeFirstResponder(nil)
    }
}
