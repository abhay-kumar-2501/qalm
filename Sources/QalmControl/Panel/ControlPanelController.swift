import AppKit
import QalmCore
import SwiftUI

/// Where the panel appears: near the mouse from the hotkey, centred from the command bar.
enum ControlPanelPlacement: Equatable, Sendable { case nearMouse, centered }

/// Shows and hides the control panel window; `ControlFeature` owns the model. Tests use a fake.
@MainActor protocol ControlPanelPresenting: AnyObject {
    var isVisible: Bool { get }
    /// Called after the window hides, whatever the reason (Esc, click away, an action).
    var onClosed: (@MainActor () -> Void)? { get set }
    func show(_ placement: ControlPanelPlacement)
    func close()
    /// The user closed it (Esc): fades out and hands focus back to their app. `close()` is for code (a hand-off).
    func dismiss()
    /// Feature stopped or every part off: hide and drop the window and its SwiftUI tree.
    func tearDown()
}

/// The control panel window. Keys are read only here, in this panel's own `sendEvent` while it
/// is key; it is not a global monitor.
@MainActor final class ControlPanel: FloatingPanel {
    var onKey: (@MainActor (ControlPanelKey) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let key = ControlPanelKeyMap.key(for: Self.input(event)) {
            onKey?(key)
            return
        }
        super.sendEvent(event)
    }

    static func input(_ event: NSEvent) -> ControlPanelKeyMap.Input {
        let flags = event.modifierFlags
        return ControlPanelKeyMap.Input(keyCode: UInt32(event.keyCode),
                                        characters: event.charactersIgnoringModifiers ?? "",
                                        shift: flags.contains(.shift),
                                        otherModifiers: !flags.intersection([.command, .control, .option]).isEmpty)
    }
}

/// The live presenter: one `ControlPanel`, built on first show; its SwiftUI tree is set on show
/// and dropped on close, so a hidden panel holds nothing that runs.
@MainActor final class ControlPanelController: ControlPanelPresenting {
    private let model: ControlPanelModel
    private(set) var panel: ControlPanel?
    var onClosed: (@MainActor () -> Void)?

    init(model: ControlPanelModel) {
        self.model = model
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(_ placement: ControlPanelPlacement) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible || panel.hostingView == nil {
            panel.setContent(ControlPanelView(model: model) { [weak self] size in self?.resize(to: size) })
            if let host = panel.hostingView {
                let size = host.fittingSize
                panel.setContentSize(NSSize(width: ControlPanelView.width, height: max(size.height, 120)))
            }
        }
        panel.show(placement == .nearMouse ? .nearMouse : .centeredOnMouseScreen)
    }

    func close() {
        panel?.close()
    }

    func dismiss() {
        panel?.dismiss()
    }

    func tearDown() {
        panel?.close()
        panel?.setContent(nil as EmptyView?)
        panel?.onKey = nil
        panel?.onClose = nil
        panel = nil
    }

    private func makePanel() -> ControlPanel {
        let panel = ControlPanel(size: NSSize(width: ControlPanelView.width, height: 420))
        panel.closesOnEscape = false            // Esc arrives through the key map
        panel.onKey = { [weak self] key in self?.model.handle(key) }
        panel.onClose = { [weak self, weak panel] in
            panel?.setContent(nil as EmptyView?)
            self?.onClosed?()
        }
        return panel
    }

    /// Follows the content height with the top edge fixed.
    private func resize(to size: CGSize) {
        guard let panel, panel.isVisible, size.height > 0,
              abs(panel.contentLayoutRect.height - size.height) > 0.5 else { return }
        var frame = panel.frame
        let height = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size)).height
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: frame.width, height: height)
        panel.setFrame(frame, display: true)
    }
}
