import AppKit
import QalmCore
import QuartzCore
import SwiftUI

/// Extra card actions the feature provides (⌘K). Each runs after the overlay has closed, except
/// saving a snippet, which keeps the card up and reports in its action bar.
struct OCRCardExtras {
    /// Hands the text to the Ask Claude path (the command bar, prefilled).
    var askClaude: (@MainActor (String) -> Void)?
    /// Saves the text as a snippet; returns the status line ("Saved as ;ocr").
    var saveSnippet: (@MainActor (String) -> String)?
    /// Opens a link, email address or phone number.
    var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
}

/// Text from screen (design spec 7.1): the frozen frame in qalm's own full-screen borderless
/// window at `.screenSaver` level. It is the key window while it is up, so every key and mouse
/// event arrives here; there is no global monitor. Detected lines are lit as pass 1 arrives; the
/// user drags, clicks or presses keys; a result card shows what pass 2 read. Esc at any stage
/// leaves the pasteboard alone and frees the frame.
@MainActor final class OCROverlay: RegionSelecting {
    private let settings: any SettingsStoring
    private let recognizer: any TextRecognizing
    var extras: OCRCardExtras

    private var panel: OCRSelectionPanel?
    private var view: OCRSelectionView?
    private var continuation: CheckedContinuation<OCRSelection?, Never>?
    private var analysisTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var readSequence = 0
    /// The text pass 2 read for the current selection, with its line breaks.
    private var readText: String?

    init(settings: any SettingsStoring, recognizer: any TextRecognizing, extras: OCRCardExtras = OCRCardExtras()) {
        self.settings = settings
        self.recognizer = recognizer
        self.extras = extras
    }

    func select(in captured: CapturedScreen, analysis: AsyncStream<OCRAnalysis>) async -> OCRSelection? {
        cancel()
        guard let screen = captured.screen ?? NSScreen.main else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let panel = OCRSelectionPanel(screen: screen)
            let view = OCRSelectionView(image: captured.image, frame: NSRect(origin: .zero, size: screen.frame.size))
            view.card.keepLineBreaks = settings.get(OCRSettings.keepLineBreaks)
            view.onUpdate = { [weak self] update in self?.apply(update) }
            view.onCommand = { [weak self] command in self?.handle(command) }
            view.onCancel = { [weak self] in self?.finish(nil) }
            panel.contentView = view
            self.panel = panel
            self.view = view
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
            analysisTask = Task { [weak view] in
                for await result in analysis {
                    guard !Task.isCancelled, let view else { break }
                    view.apply(result)
                }
            }
        }
    }

    func cancel() { finish(nil) }

    // MARK: Model updates

    private func apply(_ update: OCRSelectionModel.Update) {
        guard let view else { return }
        if update.snapped { Haptics.tick(.alignment) }
        if update.hideCard {
            readTask?.cancel()
            view.hideCard()
        }
        if update.cancel {
            finish(nil)
            return
        }
        if update.commit, let rect = view.model.rect {
            if settings.get(OCRSettings.instant) {
                // The behaviour before the card: release, copy, close.
                finish(OCRSelection(region: rect, viewSize: view.bounds.size, lineBreaks: view.card.keepLineBreaks,
                                    output: .text, text: Self.barcodeText(view.model.selectedLines)))
                return
            }
            read(rect, lines: view.model.selectedLines)
        }
    }

    /// The payloads when the selection holds only barcodes (no pass 2 needed).
    static func barcodeText(_ lines: [OCRLine]) -> String? {
        guard !lines.isEmpty, lines.allSatisfy(\.isBarcode) else { return nil }
        return lines.map(\.text).joined(separator: "\n")
    }

    /// Pass 2 (`VNRecognizeTextRequest` accurate) on the selected region; the card shows progress
    /// meanwhile. A newer selection cancels an older read.
    private func read(_ rect: CGRect, lines: [OCRLine]) {
        guard let view else { return }
        readTask?.cancel()
        readSequence += 1
        let sequence = readSequence
        readText = nil
        view.card.actions.close()
        view.card.toast = nil
        if let codes = Self.barcodeText(lines) {
            show(codes, in: view)
            return
        }
        view.card.content = .reading
        view.showCard()
        let imageSize = CGSize(width: view.image.width, height: view.image.height)
        guard let crop = OCRGeometry.cropRect(selection: rect, viewSize: view.bounds.size, imageSize: imageSize),
              let cropped = view.image.cropping(to: crop) else {
            view.card.content = .empty
            view.layoutCard()
            return
        }
        let recognizer = self.recognizer
        readTask = Task { [weak self] in
            let text = OCRText.join(await recognizer.recognize(cropped))
            guard !Task.isCancelled, let self, sequence == self.readSequence, let view = self.view else { return }
            self.show(text, in: view)
        }
    }

    private func show(_ text: String, in view: OCRSelectionView) {
        readText = text.isEmpty ? nil : text
        view.card.content = text.isEmpty ? .empty : .text(text)
        view.card.language = text.isEmpty ? nil : OCRCardText.languageName(of: text)
        view.showCard()
    }

    // MARK: Card commands

    private func handle(_ command: OCRCommand) {
        guard let view else { return }
        let card = view.card
        switch command {
        case .selection:
            break       // handled by the view's model
        case .copy:
            finish(selection(output: card.hasText ? .text : .image, lineBreaks: card.keepLineBreaks))
        case .copyOneLine:
            guard card.hasText else { return }
            finish(selection(output: .text, lineBreaks: false))
        case .append:
            guard card.hasText else { return }
            finish(selection(output: .append, lineBreaks: card.keepLineBreaks))
        case .copyImage:
            finish(selection(output: .image, lineBreaks: card.keepLineBreaks))
        case .toggleLineBreaks:
            card.keepLineBreaks.toggle()
            settings.set(OCRSettings.keepLineBreaks, card.keepLineBreaks)
            card.toast = card.keepLineBreaks ? "Keeping line breaks" : "Joining lines"
            view.layoutCard()
        case .open:
            guard let url = card.openable else { return }
            let open = extras.open
            finish(nil)
            open(url)
        case .actions:
            guard card.hasText else { return }
            card.actions.open(actionEntries())
            view.layoutCard()
        case .panelUp: card.actions.move(-1)
        case .panelDown: card.actions.move(1)
        case .panelRun:
            card.actions.runSelected()
            self.view?.layoutCard()
        case .panelClose:
            card.actions.close()
            view.layoutCard()
        case .panelBackspace: card.actions.backspace()
        case .panelType(let characters): card.actions.type(characters)
        }
    }

    private func selection(output: OCRSelection.Output, lineBreaks: Bool) -> OCRSelection? {
        guard let view, let rect = view.model.rect else { return nil }
        return OCRSelection(region: rect, viewSize: view.bounds.size, lineBreaks: lineBreaks, output: output, text: readText)
    }

    private func actionEntries() -> [ActionPanelEntry] {
        guard let view else { return [] }
        let card = view.card
        var entries: [ActionPanelEntry] = [
            ActionPanelEntry(id: "copy", title: "Copy", symbol: "doc.on.doc", shortcut: ["↩"]) { [weak self] in self?.handle(.copy) },
            ActionPanelEntry(id: "oneLine", title: "Copy as one line", symbol: "text.alignleft", shortcut: ["⌥", "↩"]) { [weak self] in
                self?.handle(.copyOneLine)
            },
            ActionPanelEntry(id: "append", title: "Add to the clipboard text", symbol: "text.append", shortcut: ["⌘", "↩"]) { [weak self] in
                self?.handle(.append)
            },
            ActionPanelEntry(id: "image", title: "Copy image", symbol: "photo", shortcut: ["⌘", "⇧", "C"]) { [weak self] in
                self?.handle(.copyImage)
            },
            ActionPanelEntry(id: "breaks", title: card.keepLineBreaks ? "Join lines" : "Keep line breaks",
                             symbol: "return", shortcut: ["L"]) { [weak self] in self?.handle(.toggleLineBreaks) },
        ]
        if let url = card.openable {
            entries.insert(ActionPanelEntry(id: "open", title: OCRCardText.openTitle(for: url), symbol: "arrow.up.forward.app",
                                            shortcut: ["⌘", "O"]) { [weak self] in self?.handle(.open) }, at: 1)
        }
        let text = card.displayText
        if let ask = extras.askClaude {
            entries.append(ActionPanelEntry(id: "claude", title: "Ask Claude about this text", symbol: "sparkle") { [weak self] in
                self?.finish(nil)
                ask(text)
            })
        }
        if let save = extras.saveSnippet {
            entries.append(ActionPanelEntry(id: "snippet", title: "Save as snippet", symbol: "text.badge.plus") { [weak self] in
                guard let view = self?.view else { return }
                view.card.toast = save(text)
                view.layoutCard()
            })
        }
        return entries
    }

    // MARK: Finish

    private func finish(_ result: OCRSelection?) {
        analysisTask?.cancel()
        analysisTask = nil
        readTask?.cancel()
        readTask = nil
        readText = nil
        view?.tearDown()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        view = nil
        let pending = continuation
        continuation = nil
        pending?.resume(returning: result)
    }
}

@MainActor final class OCRSelectionPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                   defer: false)
        level = .screenSaver
        isReleasedWhenClosed = false
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: The view

/// The frozen frame and everything on it. Draws the image and the dim itself; detected lines are
/// one-shot fading layers in `litView`; the selection chrome, guides, size capsule and loupe are
/// drawn by `chromeView`; the hint and the card are SwiftUI.
@MainActor final class OCRSelectionView: NSView {
    var onUpdate: ((OCRSelectionModel.Update) -> Void)?
    var onCommand: ((OCRCommand) -> Void)?
    var onCancel: (() -> Void)?

    let image: CGImage
    private(set) var model: OCRSelectionModel
    let card = OCRCardModel()

    private let litView = OCRLitView()
    private let chromeView = OCRChromeView()
    private let hint: NSHostingView<OCRHintCapsule>
    private var cardHost: NSHostingView<OCRResultCardView>?
    private var dwellTask: Task<Void, Never>?
    private var hintHidden = false
    private var lastDimHole: CGRect?

    // Top-left origin, to match the captured image.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(image: CGImage, frame: NSRect) {
        self.image = image
        self.model = OCRSelectionModel(bounds: CGRect(origin: .zero, size: frame.size))
        self.hint = NSHostingView(rootView: OCRHintCapsule())
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Text from screen")
        setAccessibilityHelp("Drag over text, or click a line. A selects all, Tab moves between paragraphs, Escape cancels.")
        litView.frame = bounds
        litView.autoresizingMask = [.width, .height]
        addSubview(litView)
        chromeView.frame = bounds
        chromeView.autoresizingMask = [.width, .height]
        chromeView.image = image
        addSubview(chromeView)
        addSubview(hint)
        layoutHint()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Drops the image references and pending work (the frame is freed with the view).
    func tearDown() {
        dwellTask?.cancel()
        dwellTask = nil
        litView.clear()
        chromeView.image = nil
        cardHost?.removeFromSuperview()
        cardHost = nil
        onUpdate = nil
        onCommand = nil
        onCancel = nil
    }

    override func layout() {
        super.layout()
        layoutHint()
        layoutCard()
    }

    private func layoutHint() {
        let size = hint.fittingSize
        hint.frame = NSRect(x: (bounds.width - size.width) / 2, y: 24, width: size.width, height: size.height)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    // MARK: Analysis

    func apply(_ analysis: OCRAnalysis) {
        let lines = OCRBlocks.lines(from: analysis, viewSize: bounds.size)
        model.setLines(lines)
        litView.light(lines, image: image, viewSize: bounds.size,
                      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        setAccessibilityValue(lines.isEmpty ? "No text detected" : "\(lines.count) lines detected")
        refreshChrome()
    }

    // MARK: Card

    func showCard() {
        if cardHost == nil {
            let host = NSHostingView(rootView: OCRResultCardView(model: card))
            cardHost = host
            addSubview(host)
        }
        cardHost?.isHidden = false
        refreshChrome()
        layoutCard()
        // SwiftUI settles its size on the next pass.
        DispatchQueue.main.async { [weak self] in self?.layoutCard() }
    }

    func hideCard() {
        card.actions.close()
        cardHost?.isHidden = true
        refreshChrome()
    }

    var isCardVisible: Bool { cardHost.map { !$0.isHidden } ?? false }

    func layoutCard() {
        guard let host = cardHost, !host.isHidden, let rect = model.rect else { return }
        let size = host.fittingSize
        host.frame = OCRCardText.placement(selection: rect, cardSize: size, bounds: bounds)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        OCROverlayDrawing.drawFrame(in: context, image: image, bounds: bounds, hole: model.rect)
    }

    private func refreshChrome() {
        let hole = model.rect
        if hole != lastDimHole {
            // Only the area the selection left or entered needs the image redrawn.
            let dirty = [hole, lastDimHole].compactMap { $0?.insetBy(dx: -2, dy: -2) }.reduce(CGRect.null) { $0.union($1) }
            if !dirty.isNull { setNeedsDisplay(dirty) }
            lastDimHole = hole
        }
        chromeView.state.selection = model.rect
        chromeView.state.selectedLines = model.selectedLines.map(\.rect)
        chromeView.state.showsGuides = model.phase == .idle || (model.phase == .dragging && !model.isDraggingHandle && model.rect == nil)
        chromeView.state.loupe = chromeView.state.loupe || model.isDraggingHandle
        if let pointer = chromeView.state.pointer, let host = cardHost, !host.isHidden, host.frame.contains(pointer) {
            chromeView.state.loupe = false
        }
        chromeView.needsDisplay = true
        if let rect = model.rect {
            setAccessibilityValue("\(model.selected.count) lines selected, \(Int(rect.width)) by \(Int(rect.height)) points")
        }
        if !hintHidden, model.rect != nil {
            hintHidden = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                hint.animator().alphaValue = 0
            }
        }
    }

    private func pointerMoved(_ point: CGPoint) {
        chromeView.state.pointer = point
        chromeView.state.loupe = false
        dwellTask?.cancel()
        dwellTask = Task { [weak self] in
            try? await Task.sleep(for: OCRLoupe.dwell)
            guard !Task.isCancelled, let self else { return }
            self.chromeView.state.loupe = true
            self.refreshChrome()
        }
    }

    // MARK: Events (this window only)

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(point(event))
        refreshChrome()
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        pointerMoved(p)
        let update = model.mouseDown(at: p, shift: event.modifierFlags.contains(.shift), clickCount: event.clickCount)
        refreshChrome()
        onUpdate?(update)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        pointerMoved(p)
        let update = model.mouseDragged(to: p, option: event.modifierFlags.contains(.option))
        refreshChrome()
        onUpdate?(update)
    }

    override func mouseUp(with event: NSEvent) {
        let update = model.mouseUp(at: point(event))
        refreshChrome()
        onUpdate?(update)
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func flagsChanged(with event: NSEvent) {
        chromeView.state.pixelGrid = event.modifierFlags.contains(.control)
        chromeView.needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        var mods: OCRModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.control) { mods.insert(.control) }
        guard let command = OCRKeyMap.command(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                                              modifiers: mods, cardVisible: isCardVisible,
                                              panelOpen: card.actions.isOpen) else {
            super.keyDown(with: event)
            return
        }
        if case .selection(let key) = command {
            let update = model.key(key)
            refreshChrome()
            onUpdate?(update)
        } else {
            onCommand?(command)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        let update = model.key(.escape)
        refreshChrome()
        onUpdate?(update)
    }
}

/// One layer per detected line showing the undimmed frame under it, faded in once, staggered
/// top to bottom by 8 ms (no repeating animation; Reduce Motion: a single 0.12 s fade).
@MainActor final class OCRLitView: NSView {
    private var lit: [CALayer] = []
    static let stagger: CFTimeInterval = 0.008
    static let fadeDuration: CFTimeInterval = 0.15

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func clear() {
        lit.forEach { $0.removeFromSuperlayer() }
        lit = []
    }

    func light(_ lines: [OCRLine], image: CGImage, viewSize: CGSize, reduceMotion: Bool) {
        clear()
        guard let root = layer, viewSize.width > 0, viewSize.height > 0 else { return }
        let imageSize = CGSize(width: image.width, height: image.height)
        let sx = imageSize.width / viewSize.width, sy = imageSize.height / viewSize.height
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, line) in lines.enumerated() {
            let box = line.rect.insetBy(dx: -OCRBlocks.padding, dy: -OCRBlocks.padding).intersection(CGRect(origin: .zero, size: viewSize))
            guard !box.isNull, box.width >= 1, box.height >= 1 else { continue }
            let pixels = CGRect(x: box.minX * sx, y: box.minY * sy, width: box.width * sx, height: box.height * sy).integral
            guard let crop = image.cropping(to: pixels) else { continue }
            let layer = CALayer()
            layer.contents = crop
            layer.cornerRadius = 3
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            // This view is not flipped: convert from the top-left origin.
            layer.frame = CGRect(x: box.minX, y: viewSize.height - box.maxY, width: box.width, height: box.height)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = reduceMotion ? 0.12 : Self.fadeDuration
            fade.beginTime = now + (reduceMotion ? 0 : Double(index) * Self.stagger)
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "fade")
            root.addSublayer(layer)
            lit.append(layer)
        }
        CATransaction.commit()
    }
}

/// Selection chrome, guides, size capsule and loupe, drawn in `draw(_:)`.
@MainActor final class OCRChromeView: NSView {
    var state = OCROverlayDrawing.Chrome()
    var image: CGImage?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        OCROverlayDrawing.drawChrome(in: context, state: state, image: image, bounds: bounds)
    }
}

// MARK: Drawing (shared by the live view and the offscreen renders)

enum OCROverlayDrawing {
    /// The frozen frame is dimmed by this much black (was 50 %).
    static let dim: CGFloat = 0.35
    static let selectionStroke: CGFloat = 1.5
    static let selectedFill: CGFloat = 0.22

    struct Chrome: Equatable {
        var selection: CGRect?
        var selectedLines: [CGRect] = []
        var pointer: CGPoint?
        var showsGuides = true
        var loupe = false
        var pixelGrid = false
    }

    /// The image upright in a flipped context, dimmed everywhere except `hole`.
    static func drawFrame(in context: CGContext, image: CGImage, bounds: CGRect, hole: CGRect?) {
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
        context.saveGState()
        context.addRect(bounds)
        if let hole { context.addRect(hole) }
        context.setFillColor(NSColor.black.withAlphaComponent(dim).cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }

    /// The lit lines at full strength (the live view uses fading layers instead).
    static func drawLit(in context: CGContext, image: CGImage, lines: [OCRLine], bounds: CGRect) {
        context.saveGState()
        for line in lines {
            let box = line.rect.insetBy(dx: -OCRBlocks.padding, dy: -OCRBlocks.padding)
            context.saveGState()
            context.addPath(CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.clip()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
            context.restoreGState()
        }
        context.restoreGState()
    }

    static func drawChrome(in context: CGContext, state: Chrome, image: CGImage?, bounds: CGRect) {
        let accent = NSColor.controlAccentColor
        // Selected lines: accent 22 % fill, 1.5 px stroke.
        for box in state.selectedLines {
            let path = CGPath(roundedRect: box.insetBy(dx: -OCRBlocks.padding, dy: -OCRBlocks.padding),
                              cornerWidth: 3, cornerHeight: 3, transform: nil)
            context.addPath(path)
            context.setFillColor(accent.withAlphaComponent(selectedFill).cgColor)
            context.fillPath()
            context.addPath(path)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(selectionStroke)
            context.strokePath()
        }
        // Guides through the pointer.
        if state.showsGuides, let p = state.pointer {
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.4).cgColor)
            context.setLineWidth(0.5)
            context.move(to: CGPoint(x: bounds.minX, y: p.y))
            context.addLine(to: CGPoint(x: bounds.maxX, y: p.y))
            context.move(to: CGPoint(x: p.x, y: bounds.minY))
            context.addLine(to: CGPoint(x: p.x, y: bounds.maxY))
            context.strokePath()
        }
        if let rect = state.selection {
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(selectionStroke)
            context.stroke(rect.insetBy(dx: selectionStroke / 2, dy: selectionStroke / 2))
            for handle in OCRSelectionModel.Handle.allCases {
                let c = OCRSelectionModel.center(of: handle, in: rect)
                let size = OCRSelectionModel.handleSize
                let dot = CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
                context.setFillColor(NSColor.white.cgColor)
                context.fillEllipse(in: dot)
                context.setStrokeColor(accent.cgColor)
                context.setLineWidth(1)
                context.strokeEllipse(in: dot)
            }
            drawSizeCapsule(OCRSelectionModel.sizeLabel(rect), beside: rect, bounds: bounds)
        }
        if state.loupe, let image, let p = state.pointer {
            OCRLoupe.draw(in: context, image: image, pointer: p, bounds: bounds, pixelGrid: state.pixelGrid)
        }
    }

    /// Where the size capsule goes: right of the selection's bottom-right corner, inside the
    /// selection's height; to the left of the corner inside the selection when there is no room.
    static func capsuleFrame(size: CGSize, beside rect: CGRect, bounds: CGRect) -> CGRect {
        var x = rect.maxX + 8
        if x + size.width > bounds.maxX - 4 { x = rect.maxX - 8 - size.width }
        let y = min(max(rect.maxY - size.height, bounds.minY + 4), bounds.maxY - size.height - 4)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// "412 × 96" in `.callout` monospaced digits on a dark capsule. Needs a current
    /// `NSGraphicsContext` (flipped).
    static func drawSizeCapsule(_ text: String, beside rect: CGRect, bounds: CGRect) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let textSize = label.size()
        let size = CGSize(width: ceil(textSize.width) + 16, height: ceil(textSize.height) + 6)
        let frame = capsuleFrame(size: size, beside: rect, bounds: bounds)
        let capsule = NSBezierPath(roundedRect: frame, xRadius: size.height / 2, yRadius: size.height / 2)
        NSColor.black.withAlphaComponent(0.72).setFill()
        capsule.fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        capsule.lineWidth = 0.5
        capsule.stroke()
        label.draw(at: CGPoint(x: frame.minX + 8, y: frame.minY + 3))
    }
}
