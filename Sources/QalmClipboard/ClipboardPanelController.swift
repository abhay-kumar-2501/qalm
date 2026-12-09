import AppKit
import QalmCore
import SwiftUI
import Vision

/// Where the panel opens (design spec 6.1): the frame last used on that display, kept on
/// screen; else centered 62 % up the visible frame of the mouse's screen. Pure.
enum ClipboardPlacement {
    static func frame(saved: NSRect?, visible: NSRect, defaultSize: NSSize, minimumSize: NSSize) -> NSRect {
        if let saved, saved.width >= minimumSize.width, saved.height >= minimumSize.height,
           saved.intersection(visible).width * saved.intersection(visible).height >= saved.width * saved.height * 0.5 {
            var frame = saved
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
            return frame
        }
        let size = NSSize(width: min(defaultSize.width, visible.width), height: min(defaultSize.height, visible.height))
        return NSRect(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.62 - size.height / 2,
                      width: size.width, height: size.height)
            .clamped(to: visible)
    }
}

private extension NSRect {
    func clamped(to bounds: NSRect) -> NSRect {
        var r = self
        r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
        r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
        return r
    }
}

/// Owns the history panel and the pick-an-item flow: write the pasteboard once, mark it as
/// qalm' own write, close the panel, then post ⌘V to the app that was in front.
@MainActor final class ClipboardPanelController {
    static let framesKey = SettingKey<[String: String]>("clipboard.panelFrames", default: [:])

    private let context: AppContext
    private let store: ClipboardStore
    private let pasteboard: any PasteboardAccess
    private let clear: () async -> Void

    private(set) var panel: ClipboardPanel?
    private(set) var model: ClipboardPanelModel?
    private var targetApp: NSRunningApplication?
    private let notice = ClipboardNotice()

    /// Recording state, owned by the feature (setting plus monitor).
    var isPaused: () -> Bool = { false }
    /// The note for a copy that was too large to keep. Shown once per launch, in the panel's
    /// footer: right away when the panel is open, else the next time it opens.
    static let tooLargeNote = "Too large to keep in history"
    private(set) var tooLargeNoteShown = false
    private var tooLargeNotePending = false
    var setPaused: (Bool) -> Void = { _ in }
    /// Shown after a pick without Accessibility, once the panel has closed. Replaced in tests.
    var presentPasteHint: @MainActor () -> Void = {}

    init(context: AppContext, store: ClipboardStore, pasteboard: any PasteboardAccess,
         clear: @escaping () async -> Void = {}) {
        self.context = context
        self.store = store
        self.pasteboard = pasteboard
        self.clear = clear
        presentPasteHint = { [weak self] in
            guard let self else { return }
            let permissions = self.context.permissions
            self.notice.show(openSettings: { permissions.openSystemSettings(for: .accessibility) })
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// The hotkey: a second press closes the panel the way the user does (fade out, focus back
    /// to their app), like Esc.
    func toggle() {
        if isVisible { dismiss() } else { show() }
    }

    func show(target: NSRunningApplication? = nil) {
        if context.commandBar.isVisible { context.commandBar.hide() }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = target ?? NSWorkspace.shared.frontmostApplication
        targetApp = (front?.processIdentifier == ownPID) ? nil : front

        let model = makeModel()
        let panel = self.panel ?? makePanel()
        panel.onKey = { [weak model] key in model?.handle(key) }
        panel.onFlags = { [weak model] flags in
            let held = flags.intersection([.command, .shift, .option, .control]) == .command
            if model?.showsBadges != held { model?.showsBadges = held }
        }
        panel.keyContext = { [weak model] in model?.keyContext ?? ClipboardKeyContext() }
        panel.setContent(ClipboardPanelView(model: model))
        // The window is resizable: the SwiftUI tree only sets the minimum size.
        (panel.hostingView as? NSHostingView<ClipboardPanelView>)?.sizingOptions = [.minSize]
        self.model = model
        self.panel = panel
        panel.setFrame(placementFrame(), display: false)
        panel.show(.current)
        model.startBackfill()
    }

    func close() {
        panel?.close()
    }

    /// The user closed it (Esc): fades out like the command bar and hands focus back to their app.
    func dismiss() {
        panel?.dismiss()
    }

    /// Closes the panel and releases its SwiftUI tree.
    func tearDown() {
        close()
        notice.hide()
        panel = nil
        model = nil
        targetApp = nil
    }

    /// A copy was skipped because it is too large. Only the first one speaks up.
    func noteTooLarge() {
        guard !tooLargeNoteShown else { return }
        if let model {
            tooLargeNoteShown = true
            model.flash(Self.tooLargeNote, duration: .seconds(6))
        } else {
            tooLargeNotePending = true
        }
    }

    func makeModel() -> ClipboardPanelModel {
        let model = ClipboardPanelModel(store: store)
        if tooLargeNotePending {
            tooLargeNotePending = false
            tooLargeNoteShown = true
            model.flash(Self.tooLargeNote, duration: .seconds(6))
        }
        let settings = context.settings
        model.linkIconsEnabled = { settings.get(ClipboardFeature.linkIconsKey) }
        model.excludedBundleIDs = { settings.get(ClipboardFeature.excludedBundleIDsKey) }
        model.onChoose = { [weak self] item, key in self?.choose(item, key: key) }
        model.isPaused = isPaused()
        model.handlers = ClipboardPanelHandlers(
            close: { [weak self] in self?.dismiss() },
            pasteText: { [weak self] text in self?.deliver(.text(text), copyOnly: false) },
            copy: { [weak self, weak model] content, message in
                guard let self else { return }
                self.write(content)
                model?.flash(message)
            },
            open: { [weak self] url in
                self?.close()
                NSWorkspace.shared.open(url)
            },
            reveal: { [weak self] urls in
                self?.close()
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            },
            saveImage: { [weak self] item in self?.save(item) },
            textFromImage: { [weak self] item in self?.recognizeText(in: item) },
            clearHistory: { [weak self] in
                guard let self else { return }
                self.close()
                Task { @MainActor [clear] in await clear() }
            },
            openSettings: { [weak self] in
                self?.close()
                self?.context.navigator.openSettings(.clipboard)
            },
            setPaused: { [weak self] paused in self?.setPaused(paused) })
        return model
    }

    private func makePanel() -> ClipboardPanel {
        let panel = ClipboardPanel(size: ClipboardPanelView.defaultSize, resizable: true)
        panel.minSize = ClipboardPanelView.minimumSize
        panel.contentMinSize = ClipboardPanelView.minimumSize
        panel.closesOnEscape = false
        panel.onClose = { [weak self, weak panel] in
            guard let self else { return }
            if let panel { self.rememberFrame(of: panel) }
            self.model?.tearDown()
            panel?.setContent(Optional<EmptyView>.none)
            self.model = nil
            ThumbnailLoader.shared.removeAll()
        }
        return panel
    }

    // MARK: Placement per display

    private func screenKey(_ screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { "display-\($0.uint32Value)" } ?? screen.localizedName
    }

    private func placementFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
            return NSRect(origin: .zero, size: ClipboardPanelView.defaultSize)
        }
        let saved = context.settings.get(Self.framesKey)[screenKey(screen)].map(NSRectFromString)
        return ClipboardPlacement.frame(saved: saved, visible: screen.visibleFrame,
                                        defaultSize: ClipboardPanelView.defaultSize,
                                        minimumSize: ClipboardPanelView.minimumSize)
    }

    private func rememberFrame(of panel: NSWindow) {
        guard let screen = panel.screen else { return }
        var frames = context.settings.get(Self.framesKey)
        frames[screenKey(screen)] = NSStringFromRect(panel.frame)
        context.settings.set(Self.framesKey, frames)
    }

    // MARK: Choosing

    private func choose(_ item: ClipboardItem, key: PanelKey) {
        let plainOnly = key == .pastePlain
        guard var content = store.pasteContent(for: item) else {
            model?.flash("That item could not be read.")
            return
        }
        if plainOnly { content = store.plainText(for: item).map(PasteContent.text) ?? content.primary }
        deliver(content, copyOnly: key == .copyOnly, touching: item.id)
    }

    /// Writes once (marked as qalm's own write), then closes, then pastes into the target app
    /// unless `copyOnly`. Without Accessibility the panel still closes at once (so ⌘V reaches
    /// the user's app, not the search field) and a notice that never takes focus says what to do.
    /// The paste goes through the app's one paste path: ⌘V is posted only once the target app
    /// is in front and the clipboard still holds the item, and the item stays on the clipboard.
    private func deliver(_ content: PasteContent, copyOnly: Bool, touching id: UUID? = nil) {
        let written = write(content)
        if let id { store.touch(id: id) }
        if copyOnly {
            close()
            return
        }
        guard context.permissions.status(.accessibility) == .granted else {
            close()
            presentPasteHint()
            return
        }
        let target = targetApp?.processIdentifier
        close()
        let pasteBack = context.pasteBack
        Task { @MainActor in
            await pasteBack.paste(alreadyWritten: written, into: target, what: "The item")
        }
    }

    /// Every pasteboard write of the panel: marked so the monitor does not record it again.
    @discardableResult
    private func write(_ content: PasteContent) -> Int {
        let count = pasteboard.write(content)
        context.pasteboardGuard.markOwnWrite(changeCount: count)
        return count
    }

    // MARK: Image actions

    /// Save…: an `NSSavePanel`, no sheet, after the history panel closes. The history panel never
    /// activates qalm, so qalm comes forward first (else the dialog opens behind the user's app
    /// and gets no keys), and focus goes back to their app when it closes. A failed write says so.
    private func save(_ item: ClipboardItem) {
        guard let data = store.data(for: item) else {
            model?.flash("That image could not be read.")
            return
        }
        close()
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = "Image.png"
        savePanel.level = .modalPanel
        FocusReturn.shared.recordBeforeOpening()
        NSApp.activate()
        savePanel.begin { [weak self] response in
            if response == .OK, let url = savePanel.url, let notice = Self.writeImage(data, to: url) {
                self?.context.notices.show(notice)
            }
            let otherOpen = NSApp.windows.contains { $0 !== savePanel && $0.isVisible && $0.styleMask.contains(.titled) }
            FocusReturn.shared.windowClosed(otherWindowOpen: otherOpen)
        }
    }

    static let saveFailedNoticeID = "clipboard.saveFailed"

    /// Writes a saved image. Returns the notice to show when that fails, else nil.
    static func writeImage(_ data: Data, to url: URL) -> Notice? {
        do {
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return Notice(id: saveFailedNoticeID, title: "Image not saved",
                          message: "qalm couldn't save the image there. Try another folder.",
                          symbol: "exclamationmark.triangle")
        }
    }

    /// Text from image: on-device Vision text recognition; the text is copied (own write).
    private func recognizeText(in item: ClipboardItem) {
        let url = store.blobURL(for: item)
        model?.flash("Reading text…")
        Task { @MainActor [weak self] in
            let text = await Task.detached(priority: .userInitiated) { Self.recognize(url) }.value
            guard let self, let model = self.model else { return }
            guard let text, !text.isEmpty else {
                model.flash("No text found in the image.")
                return
            }
            self.write(.text(text))
            model.flash("Copied the text from the image")
        }
    }

    nonisolated static func recognize(_ url: URL) -> String? {
        guard let image = ClipboardDetailLoader.thumbnail(at: url, maxPixels: 4096) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil else { return nil }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
