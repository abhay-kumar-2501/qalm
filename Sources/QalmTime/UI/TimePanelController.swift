import AppKit
import QalmCore
import SwiftUI

/// Owns the Plan & Time panel. The panel, its model and every subscription exist only while it
/// is on screen: closing it drops the SwiftUI tree, the controller observer, the calendar store
/// observer, the occlusion and power observers, and tells the activity bus the timer surface
/// is gone (no echo, design spec 2.8).
@MainActor final class TimePanelController {
    static let surfaceID = "time.panel"

    private let context: AppContext
    private let controller: TimeController
    private(set) var panel: FloatingPanel?
    private(set) var model: TimePanelModel?
    private var visibility: WindowActivityMonitor?
    private var powerToken: ObservationToken?
    /// Where Copy writes (tests use a private pasteboard).
    var pasteboard: NSPasteboard = .general

    init(context: AppContext, controller: TimeController) {
        self.context = context
        self.controller = controller
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// The hotkey: closes the panel only when it is on screen and has the keys; a panel that
    /// is open behind another window comes back to the front instead.
    func toggle() {
        if let panel, panel.isVisible { panel.toggle() } else { show() }
    }

    /// Shows the panel, on `tab` when given (otherwise the last tab).
    func show(tab: TimePanelTab? = nil) {
        if let panel, panel.isVisible {
            if let tab { model?.tab = tab }
            panel.orderFrontFading()
            return
        }
        let model = TimePanelModel(controller: controller)
        if let tab { model.tab = tab }
        model.copy = { [weak self] text in self?.copy(text) }
        model.openSettings = { [weak self] in self?.context.navigator.openSettings(.time) }
        model.close = { [weak self] in self?.panel?.dismiss() }
        model.attach()
        self.model = model

        let size = NSSize(width: TimePanelView.panelSize.width, height: TimePanelView.panelSize.height)
        let panel = FloatingPanel(size: size, resizable: true, title: "Plan & Time")
        panel.closesOnResignKey = false
        panel.contentMinSize = NSSize(width: TimePanelView.minimumSize.width, height: TimePanelView.minimumSize.height)
        panel.setContent(TimePanelView(model: model))
        panel.onClose = { [weak self] in self?.panelClosed() }
        self.panel = panel
        panel.show(.centeredOnMouseScreen)

        context.activities.setSurface(Self.surfaceID, of: .timer, visible: true)
        visibility = WindowActivityMonitor(window: panel) { [weak self] _ in self?.updateActivity() }
        powerToken = context.power.observe { [weak self] in self?.updateActivity() }
        updateActivity()
    }

    func close() {
        panel?.close()
        // `onClose` fires only when the panel was visible; release everything anyway.
        panelClosed()
    }

    func tearDown() {
        close()
    }

    /// Layer animations run only while the panel is visible, uncovered and the screen awake.
    func updateActivity() {
        guard let model, let panel else { return }
        visibility?.refresh()
        let visible = panel.isVisible && (visibility?.isVisible ?? false)
        model.isActive = visible && !context.power.isScreenAsleepOrLocked
        model.lowPower = context.power.isLowPowerMode
    }

    private func panelClosed() {
        guard panel != nil || model != nil else { return }
        context.activities.setSurface(Self.surfaceID, of: .timer, visible: false)
        visibility?.cancel()
        visibility = nil
        powerToken?.cancel()
        powerToken = nil
        model?.isActive = false
        model?.detach()
        model = nil
        panel?.orderOut(nil)
        panel?.setContent(nil as EmptyView?)
        panel = nil
    }

    /// A copied time stays on this Mac (no Universal Clipboard), like every other qalm copy.
    func copy(_ text: String) {
        let changeCount = LocalPasteboard.write(string: text, to: pasteboard, options: .userCopy)
        context.pasteboardGuard.markOwnWrite(changeCount: changeCount)
    }
}
