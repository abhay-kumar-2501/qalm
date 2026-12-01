import CoreGraphics

/// One display as AppKit reports it: `NSScreen.frame` and `NSScreen.visibleFrame`, in AppKit's
/// global coordinates (origin at the bottom-left of the primary display, y grows upwards).
struct ScreenInfo: Equatable, Sendable {
    var frame: CGRect
    var visibleFrame: CGRect
    /// The display is the Mac's built-in panel (`CGDisplayIsBuiltin`); used to give saved window
    /// layouts a display role.
    var isBuiltIn = false
}

/// One display in Accessibility / Core Graphics global coordinates (origin at the top-left of
/// the primary display, y grows downwards). `kAXPositionAttribute` and the bounds from
/// `CGWindowListCopyWindowInfo` use this space.
struct AXScreen: Equatable, Sendable {
    var frame: CGRect
    var visibleFrame: CGRect
    var isBuiltIn = false
}

enum ScreenGeometry {
    /// Converts a rect between AppKit and AX coordinates. The primary display (the one with the
    /// menu bar, `NSScreen.screens[0]`) is the reference: both spaces share x and differ only in
    /// the direction of y, measured from the primary display's top edge. Its own inverse.
    static func flip(_ rect: CGRect, primaryFrame: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// AppKit screens to AX screens. `screens[0]` must be the primary display, as in
    /// `NSScreen.screens`.
    static func axScreens(_ screens: [ScreenInfo]) -> [AXScreen] {
        guard let primary = screens.first?.frame else { return [] }
        return screens.map {
            AXScreen(frame: flip($0.frame, primaryFrame: primary),
                     visibleFrame: flip($0.visibleFrame, primaryFrame: primary),
                     isBuiltIn: $0.isBuiltIn)
        }
    }

    /// The screen that contains the window's centre. A window whose centre is on no screen goes
    /// to the screen it overlaps most, and failing that to the nearest screen.
    static func screenIndex(for window: CGRect, in screens: [AXScreen]) -> Int? {
        guard !screens.isEmpty else { return nil }
        let centre = CGPoint(x: window.midX, y: window.midY)
        if let i = screens.firstIndex(where: { $0.frame.contains(centre) }) { return i }
        let areas = screens.map { screen -> CGFloat in
            let overlap = screen.frame.intersection(window)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        if let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 { return best }
        return screens.indices.min {
            distance(centre, screens[$0].frame) < distance(centre, screens[$1].frame)
        }
    }

    /// Display order for next and previous display: left to right, then top to bottom.
    static func displayOrder(_ screens: [AXScreen]) -> [Int] {
        screens.indices.sorted {
            let a = screens[$0].frame, b = screens[$1].frame
            if a.minX != b.minX { return a.minX < b.minX }
            return a.minY < b.minY
        }
    }

    /// The screen after (offset +1) or before (offset -1) `index` in display order, wrapping
    /// around. nil when there is only one display.
    static func neighbour(of index: Int, offset: Int, in screens: [AXScreen]) -> Int? {
        guard screens.count > 1 else { return nil }
        let order = displayOrder(screens)
        guard let position = order.firstIndex(of: index) else { return nil }
        let next = ((position + offset) % order.count + order.count) % order.count
        return order[next]
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
