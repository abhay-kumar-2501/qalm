import AppKit
import QalmCore
import SwiftUI

// AppKit surfaces of the scale panel: the inert landing zone (9.4, "stray clicks") and the
// pointer tracker behind the POINTER OUTSIDE lamp.

/// A 200 x 140 pt area that swallows every click inside it and, on the fallback engine, receives
/// `pressureChange(with:)`. It never forwards a mouse event, so a heavy object that presses hard
/// enough to click reaches nothing under the panel.
final class LandingZoneNSView: NSView {
    var onPressure: ((Int, Double) -> Void)?
    var onCenterChange: ((CGPoint) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Swallow everything.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override func pressureChange(with event: NSEvent) {
        onPressure?(event.stage, Double(event.pressure))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportCenter()
    }

    override func layout() {
        super.layout()
        reportCenter()
    }

    private func reportCenter() {
        guard window != nil else { return }
        let rect = convert(bounds, to: nil)
        onCenterChange?(CGPoint(x: rect.midX, y: rect.midY))
    }
}

struct LandingZone: NSViewRepresentable {
    var onPressure: (Int, Double) -> Void
    var onCenterChange: (CGPoint) -> Void

    func makeNSView(context: Context) -> LandingZoneNSView {
        let view = LandingZoneNSView()
        view.onPressure = onPressure
        view.onCenterChange = onCenterChange
        return view
    }

    func updateNSView(_ view: LandingZoneNSView, context: Context) {
        view.onPressure = onPressure
        view.onCenterChange = onCenterChange
    }
}

/// Reports whether the pointer is inside the panel (tracking area, `.activeAlways`, so it works
/// while another app is active). No event monitor is involved.
final class PointerTrackerNSView: NSView {
    var onChange: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                 owner: self, userInfo: nil)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) { onChange?(false) }
    override func mouseExited(with event: NSEvent) { onChange?(true) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        onChange?(!bounds.contains(local))
    }
}

struct PointerTracker: NSViewRepresentable {
    /// Called with `true` when the pointer is outside the panel.
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> PointerTrackerNSView {
        let view = PointerTrackerNSView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: PointerTrackerNSView, context: Context) { view.onChange = onChange }
}
