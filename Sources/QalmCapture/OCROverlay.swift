import AppKit
import QalmCore
import SwiftUI

/// The frozen frame in qalm's own full-screen borderless window, with a drag-to-select rectangle.
/// All events are delivered to this window (it is the key window while it is up); there is no
/// global monitor. Esc, a right click or a drag that is too small cancels.
@MainActor final class OCROverlay: RegionSelecting {
    private let hud: HUDEnvironment
    private var panel: OCRSelectionPanel?
    private var continuation: CheckedContinuation<(selection: CGRect, viewSize: CGSize)?, Never>?

    init(hud: HUDEnvironment) { self.hud = hud }

    func select(in captured: CapturedScreen) async -> (selection: CGRect, viewSize: CGSize)? {
        cancel()
        guard let screen = captured.screen ?? NSScreen.main else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let panel = OCRSelectionPanel(screen: screen)
            let view = OCRSelectionView(image: captured.image, hud: hud, frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onFinish = { [weak self] rect, size in self?.finish(rect.map { (selection: $0, viewSize: size) }) }
            panel.contentView = view
            self.panel = panel
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ result: (selection: CGRect, viewSize: CGSize)?) {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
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
        backgroundColor = NSColor(hex: HUDHex.void)
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class OCRSelectionView: NSView {
    var onFinish: ((CGRect?, CGSize) -> Void)?

    private let image: CGImage
    private var anchor: CGPoint?
    private var current: CGPoint?
    private let hint: NSHostingView<AnyView>

    // Top-left origin, to match the captured image.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(image: CGImage, hud: HUDEnvironment, frame: NSRect) {
        self.image = image
        self.hint = NSHostingView(rootView: AnyView(OCRHint().hudEnvironment(hud)))
        super.init(frame: frame)
        hint.frame.size = hint.fittingSize
        addSubview(hint)
        layoutHint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        layoutHint()
    }

    private func layoutHint() {
        let size = hint.fittingSize
        hint.frame = NSRect(x: (bounds.width - size.width) / 2, y: 24, width: size.width, height: size.height)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: CGRect? {
        guard let anchor, let current else { return nil }
        return OCRGeometry.rect(from: anchor, to: current)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        // The CGImage is top-left origin; this view is flipped, so flip the context back to draw it upright.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()

        let dim = NSBezierPath(rect: bounds)
        if let selection { dim.append(NSBezierPath(rect: selection)); dim.windingRule = .evenOdd }
        NSColor(hex: HUDHex.void, alpha: 0.5).setFill()
        dim.fill()
        if let selection {
            NSColor(hex: HUDHex.accent).setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = HUDMetrics.hairline
            border.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        let rect = selection
        guard let rect, rect.width >= OCRGeometry.minimumSide, rect.height >= OCRGeometry.minimumSide else {
            onFinish?(nil, bounds.size)
            return
        }
        onFinish?(rect, bounds.size)
    }

    override func rightMouseDown(with event: NSEvent) { onFinish?(nil, bounds.size) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil, bounds.size) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onFinish?(nil, bounds.size) }
}

/// The one-line instruction at the top of the frozen frame.
struct OCRHint: View {
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        HStack(spacing: 8) {
            Text(HUDFormat.label("Drag over the text")).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.textPrimary)
            HUDKeycap("Esc", compact: true)
            Text(HUDFormat.label("Cancel")).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(HUDColor.panel, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        .environment(\.colorScheme, .dark)
    }
}
