import AppKit
import QalmCore
import SwiftUI

/// Owns the history panel and the pick-an-item flow: write the pasteboard once, mark it as
/// qalm' own write, close the panel, then post ⌘V to the app that was in front.
@MainActor final class ClipboardPanelController {
    private let context: AppContext
    private let store: ClipboardStore
    private let pasteboard: any PasteboardAccess

    private var panel: ClipboardPanel?
    private var model: ClipboardPanelModel?
    private var targetApp: NSRunningApplication?
    private var statusTask: Task<Void, Never>?

    init(context: AppContext, store: ClipboardStore, pasteboard: any PasteboardAccess) {
        self.context = context
        self.store = store
        self.pasteboard = pasteboard
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show(target: NSRunningApplication? = nil) {
        if context.commandBar.isVisible { context.commandBar.hide() }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = target ?? NSWorkspace.shared.frontmostApplication
        targetApp = (front?.processIdentifier == ownPID) ? nil : front

        let model = ClipboardPanelModel(store: store)
        model.onChoose = { [weak self] item, key in self?.choose(item, key: key) }
        let panel = self.panel ?? makePanel()
        panel.onKey = { [weak model] key in model?.handle(key) }
        panel.setContent(ClipboardPanelView(model: model, hud: context.hud))
        self.model = model
        self.panel = panel
        panel.show(.nearMouse)
    }

    func close() {
        statusTask?.cancel()
        statusTask = nil
        panel?.close()
    }

    /// Closes the panel and releases its SwiftUI tree.
    func tearDown() {
        close()
        panel = nil
        model = nil
        targetApp = nil
    }

    private func makePanel() -> ClipboardPanel {
        let panel = ClipboardPanel(size: NSSize(width: 580, height: 440))
        panel.onClose = { [weak self, weak panel] in
            panel?.setContent(Optional<EmptyView>.none)
            self?.model = nil
        }
        return panel
    }

    // MARK: Choosing

    private func choose(_ item: ClipboardItem, key: PanelKey) {
        let plainOnly = key == .pastePlain
        guard var content = store.pasteContent(for: item) else {
            model?.status = "That item could not be read."
            return
        }
        if plainOnly, let text = store.plainText(for: item) { content = .text(text) }

        let count = pasteboard.write(content)
        context.pasteboardGuard.markOwnWrite(changeCount: count)
        store.touch(id: item.id)

        if key == .copyOnly {
            close()
            return
        }
        guard context.permissions.status(.accessibility) == .granted else {
            copiedWithoutPaste()
            return
        }
        let target = targetApp
        close()
        Task { @MainActor [context] in
            if let target, !target.isActive { target.activate() }
            // Give the previous window a moment to become key again.
            try? await Task.sleep(for: .milliseconds(80))
            do {
                try context.keystrokes.post(.paste)
            } catch {
                context.log.error("Could not post the paste keystroke", category: "clipboard")
                NSSound.beep()
            }
        }
    }

    /// Without Accessibility qalm cannot press ⌘V: the item is on the pasteboard, say so.
    private func copiedWithoutPaste() {
        model?.status = "Copied. Press ⌘V to paste (auto-paste needs Accessibility)."
        statusTask?.cancel()
        statusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }
}
