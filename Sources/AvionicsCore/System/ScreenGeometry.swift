import AppKit

/// The notch of a screen and the menu bar band beside it, in global screen coordinates
/// (AppKit, origin bottom-left).
public struct NotchInfo: Sendable, Equatable {
    /// The notch cut-out.
    public var rect: CGRect
    /// Usable menu bar area left of the notch (`auxiliaryTopLeftArea`).
    public var leftArea: CGRect
    /// Usable menu bar area right of the notch (`auxiliaryTopRightArea`).
    public var rightArea: CGRect
    /// Height of the menu bar band (the top safe-area inset on a notched screen).
    public var menuBarHeight: CGFloat

    public init(rect: CGRect, leftArea: CGRect, rightArea: CGRect, menuBarHeight: CGFloat) {
        self.rect = rect
        self.leftArea = leftArea
        self.rightArea = rightArea
        self.menuBarHeight = menuBarHeight
    }
}

/// Screen geometry shared by the Island and the menu bar readout (spec 3.6). Computed from the
/// screen's safe-area insets and auxiliary areas, never hard-coded.
///
/// `AvionicsWindows` has an internal type of the same name; inside that module its own wins.
public enum ScreenGeometry {
    /// The notch of `screen`, or nil when it has none.
    @MainActor public static func notch(of screen: NSScreen) -> NotchInfo? {
        notch(frame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
              leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea)
    }

    /// Pure form for tests. The auxiliary areas may be screen-local (origin at the screen's
    /// bottom-left) or global; an area not inside `frame` is taken as local and offset. On the
    /// built-in display at the global origin both readings agree (SENSORS.md section 2); B
    /// verifies the other case with an external display as main (open point 2's day-1 checks).
    public static func notch(frame: CGRect, safeAreaTop: CGFloat, leftArea: CGRect?, rightArea: CGRect?) -> NotchInfo? {
        guard safeAreaTop > 0, let left = leftArea, let right = rightArea, !left.isEmpty, !right.isEmpty else { return nil }
        func global(_ r: CGRect) -> CGRect {
            frame.contains(CGPoint(x: r.midX, y: r.midY)) ? r : r.offsetBy(dx: frame.minX, dy: frame.minY)
        }
        let leftGlobal = global(left)
        let rightGlobal = global(right)
        let notchMinX = leftGlobal.maxX
        let notchMaxX = rightGlobal.minX
        guard notchMaxX > notchMinX else { return nil }
        let rect = CGRect(x: notchMinX, y: frame.maxY - safeAreaTop, width: notchMaxX - notchMinX, height: safeAreaTop)
        return NotchInfo(rect: rect, leftArea: leftGlobal, rightArea: rightGlobal, menuBarHeight: safeAreaTop)
    }
}
