import CoreGraphics

/// Pure frame arithmetic for snapping. Every rect here is in AX coordinates (top-left origin of
/// the primary display, y down), and `visible` is the target screen's converted `visibleFrame`,
/// so results stay clear of the menu bar (including the taller notch menu bar) and the Dock.
enum SnapGeometry {
    /// Width fractions a side-half key cycles through on repeated presses.
    static let halfCycle: [CGFloat] = [1.0 / 2.0, 2.0 / 3.0, 1.0 / 3.0]

    /// Tolerance in points for "the window is where we put it".
    static let tolerance: CGFloat = 1

    /// The frame for a placement action. `step` indexes `halfCycle` for the left and right halves
    /// and is ignored otherwise (top and bottom are always the half). Not used for the display moves (see `moved(_:from:to:)`).
    static func frame(for action: SnapAction, step: Int = 0, window: CGRect, visible: CGRect) -> CGRect {
        let f = action.cyclesSize ? halfCycle[((step % halfCycle.count) + halfCycle.count) % halfCycle.count] : 0.5
        let portrait = visible.height > visible.width
        switch action {
        case .leftHalf: return region(visible, x: 0, f, y: 0, 1)
        case .rightHalf: return region(visible, x: 1 - f, 1, y: 0, 1)
        case .topHalf: return region(visible, x: 0, 1, y: 0, 0.5)
        case .bottomHalf: return region(visible, x: 0, 1, y: 0.5, 1)
        case .topLeft: return region(visible, x: 0, 0.5, y: 0, 0.5)
        case .topRight: return region(visible, x: 0.5, 1, y: 0, 0.5)
        case .bottomLeft: return region(visible, x: 0, 0.5, y: 0.5, 1)
        case .bottomRight: return region(visible, x: 0.5, 1, y: 0.5, 1)
        case .firstThird, .centerThird, .lastThird:
            let i: CGFloat = action == .firstThird ? 0 : (action == .centerThird ? 1 : 2)
            // Columns on landscape screens, rows (top to bottom) on portrait screens.
            return portrait
                ? region(visible, x: 0, 1, y: i / 3, (i + 1) / 3)
                : region(visible, x: i / 3, (i + 1) / 3, y: 0, 1)
        case .maximize:
            return visible
        case .center, .nextDisplay, .previousDisplay:
            return centered(window.size, in: visible)
        }
    }

    /// `size` (clamped to `visible`) centred in `visible`, on whole points.
    static func centered(_ size: CGSize, in visible: CGRect) -> CGRect {
        let w = min(size.width, visible.width), h = min(size.height, visible.height)
        return CGRect(x: (visible.minX + (visible.width - w) / 2).rounded(),
                      y: (visible.minY + (visible.height - h) / 2).rounded(),
                      width: w, height: h)
    }

    /// Moves a window to another screen, keeping its position and size as fractions of the
    /// visible frame. The result is clamped to fit inside the destination.
    static func moved(_ window: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return centered(window.size, in: destination) }
        let fx = (window.minX - source.minX) / source.width
        let fy = (window.minY - source.minY) / source.height
        let fw = window.width / source.width
        let fh = window.height / source.height
        let w = min((fw * destination.width).rounded(), destination.width)
        let h = min((fh * destination.height).rounded(), destination.height)
        var x = destination.minX + (fx * destination.width).rounded()
        var y = destination.minY + (fy * destination.height).rounded()
        x = min(max(x, destination.minX), destination.maxX - w)
        y = min(max(y, destination.minY), destination.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Where to put a window the app would not size exactly as asked (a minimum size, or
    /// Terminal's character cells). Edges of `target` that lie on an edge of `visible` stay
    /// put: a right-half window stays flush right, a bottom quarter stays on the bottom. A
    /// target touching neither side of an axis keeps its centre. The result is then kept inside
    /// `visible`; a window larger than `visible` is pinned to the left and top so its title bar
    /// stays reachable.
    static func anchoredOrigin(target: CGRect, actualSize: CGSize, visible: CGRect) -> CGPoint {
        let x = anchor(start: target.minX, end: target.maxX, length: actualSize.width,
                       boundsStart: visible.minX, boundsEnd: visible.maxX)
        let y = anchor(start: target.minY, end: target.maxY, length: actualSize.height,
                       boundsStart: visible.minY, boundsEnd: visible.maxY)
        return CGPoint(x: x, y: y)
    }

    /// Whether two frames match within `tolerance`.
    static func matches(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = SnapGeometry.tolerance) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Which step of `halfCycle` a side-half key should use: the next one when the same key was the
    /// last snap of this window and the window has not moved since, else the first.
    static func cycleStep(action: SnapAction, previous: (action: SnapAction, step: Int, frame: CGRect)?,
                          current: CGRect) -> Int {
        guard action.cyclesSize, let previous, previous.action == action,
              matches(previous.frame, current, tolerance: 2) else { return 0 }
        return (previous.step + 1) % halfCycle.count
    }

    // MARK: - Helpers

    /// Sub-rectangle of `r` between fractions `x0...x1` and `y0...y1` (y from the top). Edges
    /// are rounded to whole points independently, so neighbouring tiles share an edge exactly
    /// and fractions 0 and 1 land exactly on the visible frame's edges.
    static func region(_ r: CGRect, x x0: CGFloat, _ x1: CGFloat, y y0: CGFloat, _ y1: CGFloat) -> CGRect {
        let left = edge(r.minX, r.maxX, x0), right = edge(r.minX, r.maxX, x1)
        let top = edge(r.minY, r.maxY, y0), bottom = edge(r.minY, r.maxY, y1)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private static func edge(_ lo: CGFloat, _ hi: CGFloat, _ fraction: CGFloat) -> CGFloat {
        if fraction <= 0 { return lo }
        if fraction >= 1 { return hi }
        return lo + ((hi - lo) * fraction).rounded()
    }

    private static func anchor(start: CGFloat, end: CGFloat, length: CGFloat,
                               boundsStart: CGFloat, boundsEnd: CGFloat) -> CGFloat {
        let touchesStart = abs(start - boundsStart) <= tolerance
        let touchesEnd = abs(end - boundsEnd) <= tolerance
        var origin: CGFloat
        if touchesStart {
            origin = start
        } else if touchesEnd {
            origin = end - length
        } else {
            origin = ((start + end) / 2 - length / 2).rounded()
        }
        if length <= boundsEnd - boundsStart {
            origin = min(max(origin, boundsStart), boundsEnd - length)
        } else {
            origin = boundsStart
        }
        return origin
    }
}
