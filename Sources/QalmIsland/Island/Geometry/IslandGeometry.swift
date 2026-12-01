import CoreGraphics
import Foundation
import QalmCore

/// One display as the Island sees it. Global AppKit coordinates (origin bottom-left of the
/// primary display).
struct IslandScreen: Sendable, Equatable {
    /// `NSScreenNumber` (the `CGDirectDisplayID`).
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect
    /// From `ScreenGeometry.notch(of:)`; nil on a display without one, or in a mode that hides it.
    var notch: NotchInfo?
    var isBuiltIn: Bool
    /// The display with the key window (`NSScreen.main`).
    var isMain: Bool
}

/// Which displays get an Island (6.3, `island.display`).
enum IslandDisplaySelection {
    static func select(_ mode: IslandDisplayMode, screens: [IslandScreen]) -> [IslandScreen] {
        let main = screens.first(where: \.isMain) ?? screens.first
        switch mode {
        case .notch:
            // The built-in display while it has a notch and is active; with the lid closed (or a
            // mode without the notch) the pill goes on the main display.
            if let notched = screens.first(where: { $0.isBuiltIn && $0.notch != nil }) { return [notched] }
            return main.map { [$0] } ?? []
        case .main:
            return main.map { [$0] } ?? []
        case .all:
            return screens
        }
    }
}

/// The Island's state as far as geometry is concerned (6.1).
enum IslandVisualState: Sendable, CaseIterable {
    case idle, live, peek, expanded
}

/// Pure frames of the Island windows on one display, and the hit-test rule C13 rests on
/// (spec 6.2): a point in the menu bar band is the Island's only inside the notch rectangle; the
/// tray and the pill are exact rectangles below the band.
struct IslandGeometry: Sendable, Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
    /// The notch rectangle, or nil (the pill).
    let notch: CGRect?

    init(frame: CGRect, visibleFrame: CGRect, notch: CGRect?) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.notch = notch
    }

    init(screen: IslandScreen) {
        self.init(frame: screen.frame, visibleFrame: screen.visibleFrame, notch: screen.notch?.rect)
    }

    var usesPill: Bool { notch == nil }

    /// Height of the menu bar band: what the screen leaves out of `visibleFrame` at the top, at
    /// least the notch's height. With the bar auto-hidden (nothing left out) the notch height, or
    /// the classic bar height on a display without a notch.
    var bandHeight: CGFloat {
        let reserved = frame.maxY - visibleFrame.maxY
        return max(reserved, notch?.height ?? 0, reserved > 0 ? 0 : IslandConstants.fallbackBandHeight)
    }

    /// Bottom edge of the menu bar band (`visibleFrame.maxY` while the bar shows).
    var bandBottom: CGFloat { frame.maxY - bandHeight }

    /// The whole menu bar band of this display.
    var band: CGRect { CGRect(x: frame.minX, y: bandBottom, width: frame.width, height: bandHeight) }

    /// `IslandCore`: exactly the notch rectangle.
    var core: CGRect? { notch }

    /// The notch widened by the wing widths (the black shape in the band).
    func wingSpan(left: CGFloat, right: CGFloat) -> CGRect? {
        guard let notch else { return nil }
        return CGRect(x: notch.minX - left, y: notch.minY, width: notch.width + left + right, height: notch.height)
    }

    /// The Peek tab: the notch's width, directly under it.
    var peek: CGRect? {
        guard let notch else { return nil }
        return CGRect(x: notch.minX, y: notch.minY - IslandConstants.peekHeight,
                      width: notch.width, height: IslandConstants.peekHeight)
    }

    /// The pill on a display without a notch: centred, below the band.
    var pill: CGRect? {
        guard notch == nil else { return nil }
        return CGRect(x: frame.midX - IslandConstants.pillWidth / 2,
                      y: bandBottom - IslandConstants.pillGap - IslandConstants.pillHeight,
                      width: IslandConstants.pillWidth, height: IslandConstants.pillHeight)
    }

    /// `IslandTray`: centred on the notch (or the pill) with its top edge at the bottom of the
    /// band (or of the pill), kept inside the display horizontally.
    func tray(height: CGFloat) -> CGRect {
        let top = pill?.minY ?? bandBottom
        let centre = notch?.midX ?? frame.midX
        let width = min(IslandConstants.trayWidth, frame.width)
        // Whole points: AppKit places window origins on whole points, so the frame stays exact.
        let x = min(max((centre - width / 2).rounded(.down), frame.minX), frame.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    /// `IslandWings`: a fixed frame large enough for the widest wings, the fillets and the Peek
    /// tab, so wing changes animate inside it without resizing the window. It ignores the mouse.
    var wingsWindowFrame: CGRect? {
        guard let notch else { return nil }
        let reach = IslandConstants.activityWingWantedMax + IslandConstants.fillet
        let bottom = notch.minY - max(IslandConstants.peekHeight, IslandConstants.fillet + (notch.minY - bandBottom))
        let rect = CGRect(x: notch.minX - reach, y: bottom, width: notch.width + 2 * reach, height: frame.maxY - bottom)
        return rect.intersection(frame)
    }

    /// The rectangles that accept the mouse in `state`.
    /// - Parameters:
    ///   - trayHeight: the tray's height while expanded.
    ///   - pillVisible: whether the pill is on screen (it hides while idle unless `island.pillWhenIdle`).
    func interactiveRects(state: IslandVisualState, trayHeight: CGFloat, pillVisible: Bool) -> [CGRect] {
        var rects: [CGRect] = []
        if let core { rects.append(core) }
        if let pill, pillVisible || state == .expanded { rects.append(pill) }
        if state == .expanded { rects.append(tray(height: trayHeight)) }
        return rects
    }

    /// Hit test (spec 6.6 item 2): true only inside the notch rectangle, the tray while expanded
    /// or the pill while shown.
    func acceptsMouse(_ point: CGPoint, state: IslandVisualState, trayHeight: CGFloat = IslandConstants.trayMinHeight,
                      pillVisible: Bool = true) -> Bool {
        interactiveRects(state: state, trayHeight: trayHeight, pillVisible: pillVisible).contains { $0.contains(point) }
    }

    /// `rect` in the coordinates of a view filling `window` (origin top-left, as SwiftUI draws).
    static func local(_ rect: CGRect, in window: CGRect) -> CGRect {
        CGRect(x: rect.minX - window.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Height of the expanded tray and what fits in it (96 to 188 pt, spec 6.1).
struct IslandTrayLayout: Sendable, Equatable {
    static let padding: CGFloat = 10
    static let headerHeight: CGFloat = 30
    static let detailLineHeight: CGFloat = 13
    static let rulerHeight: CGFloat = 8
    static let otherLineHeight: CGFloat = 16
    static let tilesHeight: CGFloat = 38
    static let actionsHeight: CGFloat = 26
    static let gap: CGFloat = 4
    static let maxDetailLines = 2

    var height: CGFloat
    /// Lines under the primary's title: its subtitle and its rows joined.
    var detailLines: Int
    var showsOthers: Bool
    var showsActions: Bool

    static func make(detailLines: Int, hasOthers: Bool, hasActions: Bool) -> IslandTrayLayout {
        var layout = IslandTrayLayout(height: 0, detailLines: min(max(detailLines, 0), maxDetailLines),
                                      showsOthers: hasOthers, showsActions: hasActions)
        layout.height = layout.measure()
        // Never taller than the maximum: drop the others line, then detail lines.
        if layout.height > IslandConstants.trayMaxHeight, layout.showsOthers {
            layout.showsOthers = false
            layout.height = layout.measure()
        }
        while layout.height > IslandConstants.trayMaxHeight, layout.detailLines > 0 {
            layout.detailLines -= 1
            layout.height = layout.measure()
        }
        layout.height = min(max(layout.height, IslandConstants.trayMinHeight), IslandConstants.trayMaxHeight)
        return layout
    }

    /// Rows stacked with `gap` between every two of them (as the tray's VStack lays them out).
    private func measure() -> CGFloat {
        var rows: [CGFloat] = [Self.headerHeight]
        rows += Array(repeating: Self.detailLineHeight, count: detailLines)
        rows.append(Self.rulerHeight)
        if showsOthers { rows.append(Self.otherLineHeight) }
        rows.append(Self.tilesHeight)
        if showsActions { rows.append(Self.actionsHeight) }
        return 2 * Self.padding + rows.reduce(0, +) + CGFloat(rows.count - 1) * Self.gap
    }
}
