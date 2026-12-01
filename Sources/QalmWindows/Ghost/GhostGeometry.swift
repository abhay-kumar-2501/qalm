import CoreGraphics

/// Pure geometry of the snap ghost (design spec 4.2). Window frames arrive in AX space (top-left
/// origin of the primary display, y down); the ghost panel lives in AppKit space (bottom-left
/// origin, y up). The panel covers the union of the old and new frames plus `padding`, on the
/// destination display only; the two shapes are given in the panel's own coordinates.
enum GhostGeometry {
    /// Room around the union of both frames, so the stroke and the spring's overshoot fit.
    static let padding: CGFloat = 16
    /// Width of the sliver a ghost grows from when the window came from another display.
    static let edgeSliver: CGFloat = 8
    /// Corner radius of the ghost shape.
    static let cornerRadius: CGFloat = 14

    /// The edge of the destination display a window crossed in from.
    enum Edge: Equatable, Sendable { case left, right, top, bottom }

    struct Plan: Equatable, Sendable {
        /// The panel's frame in AppKit global coordinates.
        var panelFrame: CGRect
        /// Start shape in panel coordinates (bottom-left origin); nil means no travel.
        var start: CGRect?
        /// Resting shape in panel coordinates.
        var end: CGRect
        /// Index of the destination display in the screens passed in.
        var screenIndex: Int
        /// Set when the window came from another display.
        var enteredFrom: Edge?
    }

    /// AX rect → AppKit rect. `primaryHeight` is the primary display's height (its AppKit frame
    /// starts at 0, 0, so its top edge is the AX origin).
    static func cocoaRect(fromAX rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// AppKit rect → AX rect; the inverse of `cocoaRect(fromAX:primaryHeight:)`.
    static func axRect(fromCocoa rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Where the ghost goes for a window moved from `from` to `to` (both AX). `screens` are
    /// AppKit screens, primary first (`NSScreen.screens`). `travel` false (Reduce Motion, or no
    /// pre-snap frame) gives an outline at the destination only. nil when there are no screens.
    static func plan(from: CGRect?, to: CGRect, screens: [ScreenInfo], travel: Bool = true) -> Plan? {
        guard let primary = screens.first?.frame else { return nil }
        let axScreens = ScreenGeometry.axScreens(screens)
        guard let index = ScreenGeometry.screenIndex(for: to, in: axScreens) else { return nil }
        let display = axScreens[index].frame

        var startAX: CGRect?
        var edge: Edge?
        if travel, let from, !SnapGeometry.matches(from, to, tolerance: 0.5) {
            if ScreenGeometry.screenIndex(for: from, in: axScreens) == index {
                startAX = from
            } else {
                let side = entryEdge(from: from, into: display)
                edge = side
                startAX = sliver(of: to, at: side, of: display)
            }
        }

        let union = (startAX.map { $0.union(to) } ?? to).insetBy(dx: -padding, dy: -padding)
        let panelAX = union.intersection(display)
        guard !panelAX.isNull, panelAX.width > 0, panelAX.height > 0 else { return nil }
        let panel = cocoaRect(fromAX: panelAX, primaryHeight: primary.height)
        func local(_ ax: CGRect) -> CGRect {
            let cocoa = cocoaRect(fromAX: ax, primaryHeight: primary.height)
            return cocoa.offsetBy(dx: -panel.minX, dy: -panel.minY)
        }
        return Plan(panelFrame: panel, start: startAX.map(local), end: local(to), screenIndex: index,
                    enteredFrom: edge)
    }

    /// The side of `display` (AX) facing the window's old centre.
    static func entryEdge(from: CGRect, into display: CGRect) -> Edge {
        let centre = CGPoint(x: from.midX, y: from.midY)
        let dx = centre.x < display.minX ? display.minX - centre.x : (centre.x > display.maxX ? centre.x - display.maxX : 0)
        let dy = centre.y < display.minY ? display.minY - centre.y : (centre.y > display.maxY ? centre.y - display.maxY : 0)
        if dx >= dy {
            return centre.x < display.midX ? .left : .right
        }
        return centre.y < display.midY ? .top : .bottom
    }

    /// A thin rect on the display edge, spanning `target` along that edge (AX).
    static func sliver(of target: CGRect, at edge: Edge, of display: CGRect) -> CGRect {
        switch edge {
        case .left: return CGRect(x: display.minX, y: target.minY, width: edgeSliver, height: target.height)
        case .right: return CGRect(x: display.maxX - edgeSliver, y: target.minY, width: edgeSliver, height: target.height)
        case .top: return CGRect(x: target.minX, y: display.minY, width: target.width, height: edgeSliver)
        case .bottom: return CGRect(x: target.minX, y: display.maxY - edgeSliver, width: target.width, height: edgeSliver)
        }
    }

    /// "960 × 1080": the size label.
    static func sizeText(_ frame: CGRect) -> String {
        "\(Int(frame.width.rounded())) × \(Int(frame.height.rounded()))"
    }

    /// Layout apply: the delay of the n-th ghost (20 ms apart), nil past the cap of 12.
    static let staggerStep: Double = 0.02
    static let maxLayoutGhosts = 12
    static func staggerDelay(index: Int) -> Double? {
        index < maxLayoutGhosts && index >= 0 ? Double(index) * staggerStep : nil
    }
}
