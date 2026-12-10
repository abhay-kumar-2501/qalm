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
    /// Points to pixels (`NSScreen.backingScaleFactor`).
    var scale: CGFloat

    /// The hardware notch as the Island draws it (a virtual one without a notch).
    var metrics: NotchMetrics {
        NotchMetrics(notch: notch, frame: frame, bandHeight: IslandGeometry.bandHeight(frame: frame, visibleFrame: visibleFrame,
                                                                                  notchHeight: notch?.rect.height),
                     scale: scale)
    }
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

/// What the Island's one shape is doing.
enum IslandMode: Sendable, Equatable {
    /// Exactly the notch: nothing visible.
    case closed
    /// Wings either side of the notch (equal or not, see `IslandWings`), plus `strip` points
    /// under the notch row (the level bar of a volume or brightness readout).
    case wings(IslandWings)
    /// The wings had no room: the content sits in a strip under the notch; `ear` is the top
    /// radius the menu bar beside the notch can take.
    case below(ear: CGFloat)
    /// The details along the bezel: both sides widened equally along the top edge, square top
    /// corners, the notch's bottom radius, at most a few points taller than the notch. Entered for
    /// a few seconds by an event, or held by a click (`IslandPointer.isBezel`).
    case bezel(IslandBezel)
    /// The drop-down card (from the bezel bar's chevron): one width from the top of the screen to
    /// its bottom, centered on the notch, so its top edge runs flush along the top of the screen
    /// across its whole width and nothing floats under the menu bar. `side`: how far it reaches
    /// past the notch on each side, the bezel bar's own reach (`IslandPlanner.bezel`, the one
    /// width rule), so it hangs from the bar exactly as wide; nil: the default card width.
    /// `neck`: how far the card may reach past the notch inside the menu bar band when a privacy
    /// indicator or a status item is nearer than `side` (never covered, design spec 6): the band
    /// part keeps to that neck and the card widens only below the band. Nil: no neck.
    case expanded(height: CGFloat, side: CGFloat? = nil, neck: CGFloat? = nil)

    /// Equal wings of `wing` points each, the symbol left and the value right.
    static func wings(wing: CGFloat, strip: CGFloat) -> IslandMode {
        .wings(IslandWings(left: wing, right: wing, strip: strip))
    }

    var isExpanded: Bool { if case .expanded = self { true } else { false } }
    var isBezel: Bool { if case .bezel = self { true } else { false } }
    var isClosed: Bool { self == .closed }
}

/// The geometry-level state, for diagnostics and the hit-test tests.
enum IslandVisualState: Sendable, CaseIterable {
    case idle, live, peek, expanded

    init(_ mode: IslandMode) {
        switch mode {
        case .closed: self = .idle
        case .wings, .bezel: self = .live
        case .below: self = .peek
        case .expanded: self = .expanded
        }
    }
}

/// What the SwiftUI shape animates to: its bounding size (top edge on the top of the screen on a
/// notched display) and its radii. No Island shape casts a shadow or draws an edge stroke.
struct IslandShapeSpec: Sendable, Equatable {
    var size: CGSize
    /// The concave ear at the top-left corner (convex top corners for the pill).
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// True on a notched display: the top corners flare outward into the menu bar.
    var concaveTop: Bool
    /// The shape's center less the notch's center: always 0 (every shape is centered on the notch).
    var centerOffset: CGFloat = 0
    /// A narrower part inside the menu bar band (`IslandShape` can draw one); the geometry never
    /// produces one any more: every shape is one width from the top of the screen down.
    var neck: CGRect?

    /// The top-right ear: always the top-left one (one width rule, both sides equal).
    var rightTopRadius: CGFloat { topRadius }
}

/// Pure geometry of one display's Island: one continuous black shape whose top edge is the top of
/// the screen and which contains the notch, in every mode; and the panel frame and hit rule C13
/// rests on: the panel is an exact rectangle that is the visible shape's bounding box, so a menu
/// bar click outside the Island is never taken,
/// and while nothing happens that rectangle is exactly the notch, where macOS draws nothing.
struct IslandGeometry: Sendable, Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
    /// The hardware cutout, pixel-aligned (`NotchMetrics`), or nil (the pill).
    let notch: CGRect?
    /// The cutout's bottom radius: closed, wings, strip and bar keep their bottom corners
    /// in step with it (`bottomRadius(depth:)`).
    let notchRadius: CGFloat
    /// Points to pixels: every shape edge lands on the display's pixel grid.
    let scale: CGFloat
    /// The centerline every shape is mirrored about: the cutout's center (the screen's without one).
    let centerX: CGFloat

    init(screen: IslandScreen) {
        self.init(frame: screen.frame, visibleFrame: screen.visibleFrame, metrics: screen.metrics)
    }

    init(frame: CGRect, visibleFrame: CGRect, metrics: NotchMetrics) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        notch = metrics.isVirtual ? nil : metrics.rect
        notchRadius = metrics.bottomRadius
        scale = metrics.scale
        centerX = metrics.centerX
    }

    var usesPill: Bool { notch == nil }

    /// Height of the menu bar band: what the screen leaves out of `visibleFrame` at the top, at
    /// least the notch's height. With the bar auto-hidden (nothing left out) the notch height, or
    /// the classic bar height on a display without a notch.
    var bandHeight: CGFloat { Self.bandHeight(frame: frame, visibleFrame: visibleFrame, notchHeight: notch?.height) }

    static func bandHeight(frame: CGRect, visibleFrame: CGRect, notchHeight: CGFloat?) -> CGFloat {
        let reserved = frame.maxY - visibleFrame.maxY
        return max(reserved, notchHeight ?? 0, reserved > 0 ? 0 : IslandConstants.fallbackBandHeight)
    }

    /// `value` on the display's pixel grid.
    func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    /// The bottom radius of a shape along the bezel whose bottom edge runs `depth` points below the
    /// cutout's: the cutout's own radius plus that depth (the corner widens as the shape deepens), so
    /// the closed shape and flat wings have exactly the hardware's corner. At most the card's.
    func bottomRadius(depth: CGFloat) -> CGFloat {
        min(aligned(notchRadius + max(0, depth)), IslandConstants.openBottomRadius)
    }

    /// Bottom edge of the menu bar band (`visibleFrame.maxY` while the bar shows).
    var bandBottom: CGFloat { frame.maxY - bandHeight }

    /// The whole menu bar band of this display.
    var band: CGRect { CGRect(x: frame.minX, y: bandBottom, width: frame.width, height: bandHeight) }

    /// The closed Island: exactly the notch rectangle.
    var core: CGRect? { notch }

    /// The pill on a display without a notch: centered, below the band.
    var pill: CGRect? {
        guard notch == nil else { return nil }
        return CGRect(x: frame.midX - IslandConstants.pillWidth / 2,
                      y: bandBottom - IslandConstants.pillGap - IslandConstants.pillHeight,
                      width: IslandConstants.pillWidth, height: IslandConstants.pillHeight)
    }

    /// Half the extra width of the expanded shape beside the notch, in whole points so the shape
    /// stays centered on the notch.
    var expandedSide: CGFloat {
        guard let notch else { return 0 }
        return max(0, ((IslandConstants.expandedWidth - notch.width) / 2).rounded(.down))
    }

    /// The shape's bounding rectangle in `mode` (global AppKit coordinates). On a notched display
    /// its top edge is the top of the screen and it always contains the notch.
    func rect(for mode: IslandMode) -> CGRect {
        guard let notch else { return pillRect(for: mode) }
        let top = frame.maxY
        // Each side's reach on the pixel grid, the same both sides: mirrored about the cutout.
        func around(side: CGFloat, height: CGFloat) -> CGRect {
            let side = aligned(max(0, side))
            return CGRect(x: notch.minX - side, y: top - height, width: notch.width + 2 * side, height: height)
        }
        switch mode {
        case .closed:
            return notch
        case .wings(let wings):
            return around(side: wings.side + wings.ear, height: notch.height + wings.strip)
        case .below(let ear):
            return around(side: ear, height: notch.height + IslandConstants.belowStrip)
        case .bezel(let bezel):
            return around(side: bezel.side, height: bezel.height)
        case .expanded(let height, let side, _):
            return around(side: side ?? expandedSide, height: max(height, notch.height))
        }
    }

    private func pillRect(for mode: IslandMode) -> CGRect {
        let pill = self.pill ?? .zero
        guard case .expanded(let height, _, _) = mode else { return pill }
        let width = min(IslandConstants.pillExpandedWidth, frame.width)
        return CGRect(x: (frame.midX - width / 2).rounded(.down), y: pill.maxY - height, width: width, height: height)
    }

    func shape(for mode: IslandMode) -> IslandShapeSpec {
        let size = rect(for: mode).size
        guard notch != nil else {
            let radius = mode.isExpanded ? IslandConstants.openBottomRadius : IslandConstants.pillHeight / 2
            return IslandShapeSpec(size: size, topRadius: radius, bottomRadius: radius, concaveTop: false)
        }
        // Along the bezel every bottom corner follows the cutout's radius (`bottomRadius(depth:)`).
        let depth = size.height - (notch?.height ?? 0)
        switch mode {
        case .closed:
            // Exactly the cutout: no ear, so the body spans the notch's full width and its bottom
            // corners are the hardware's.
            return IslandShapeSpec(size: size, topRadius: 0, bottomRadius: bottomRadius(depth: 0), concaveTop: true)
        case .wings(let wings):
            return IslandShapeSpec(size: size, topRadius: wings.ear, bottomRadius: bottomRadius(depth: depth),
                                   concaveTop: true)
        case .below(let ear):
            return IslandShapeSpec(size: size, topRadius: ear, bottomRadius: bottomRadius(depth: depth), concaveTop: true)
        case .bezel:
            // Square top corners on the top edge of the screen (no ear).
            return IslandShapeSpec(size: size, topRadius: 0, bottomRadius: bottomRadius(depth: depth), concaveTop: true)
        case .expanded(_, let side, let neck):
            // Square top corners, like the bar it opens from: flush along the top across its width.
            var spec = IslandShapeSpec(size: size, topRadius: 0, bottomRadius: IslandConstants.openBottomRadius,
                                       concaveTop: true)
            if let neckRect = neckRect(side: side ?? expandedSide, neck: neck) {
                // Inside the band only the neck: a privacy indicator or status item is near.
                spec.neck = CGRect(x: neckRect.minX - rect(for: mode).minX, y: 0, width: neckRect.width,
                                   height: neckRect.height)
            }
            return spec
        }
    }

    /// Height of the card's neck, where the expanded content starts: on a notched display exactly
    /// the notch (`safeAreaInsets.top`, pixel-aligned by `NotchMetrics`), never the band when the
    /// band is taller, so the card's top joins the cutout with no step; the menu bar band without one.
    var neckHeight: CGFloat { notch?.height ?? bandHeight }

    /// Where the expanded content starts (the bottom of the band; 0 for the pill), its side ear
    /// and the open shape's width: the inputs of `IslandExpandedLayout`, the same for the
    /// controller and the view.
    var expandedTopInset: CGFloat { notch == nil ? 0 : neckHeight }
    var expandedEar: CGFloat { notch == nil ? 0 : IslandConstants.openTopRadius }
    var expandedShapeWidth: CGFloat { expandedShapeWidth(side: nil) }
    func expandedShapeWidth(side: CGFloat?) -> CGFloat {
        rect(for: .expanded(height: IslandConstants.expandedMinHeight, side: side)).width
    }

    /// What the visible shape covers in `mode` (global AppKit): its bounding rectangle, one
    /// width from the top of the screen down. The pointer's tracking areas follow it.
    func visibleRects(for mode: IslandMode) -> [CGRect] {
        let whole = rect(for: mode)
        guard case .expanded(_, let side, let neck) = mode, let neckRect = neckRect(side: side ?? expandedSide, neck: neck)
        else { return [whole] }
        // The neck in the band, the card's body below it: nothing beside the neck in the band. When
        // the band is taller than the notch (the neck's height), the body's sliver inside the menu
        // bar beside the neck never takes a click (B6): the neck's column reaches down to the band's
        // bottom and the body starts there, so the two still meet.
        let bodyTop = min(neckRect.minY, bandBottom)
        let neckHit = CGRect(x: neckRect.minX, y: bodyTop, width: neckRect.width, height: neckRect.maxY - bodyTop)
        let body = CGRect(x: whole.minX, y: whole.minY, width: whole.width, height: max(0, bodyTop - whole.minY))
        return [neckHit, body].filter { !$0.isEmpty }
    }

    /// The card's neck in the band (global AppKit), when `neck` is narrower than `side`.
    private func neckRect(side: CGFloat, neck: CGFloat?) -> CGRect? {
        guard let notch, let neck, neck < side else { return nil }
        let reach = max(0, neck)
        return CGRect(x: notch.minX - reach, y: frame.maxY - neckHeight, width: notch.width + 2 * reach, height: neckHeight)
    }

    /// The panel frame for `mode`: exactly the shape's bounding rectangle (no shadow room: no
    /// Island shape casts one).
    func panelFrame(for mode: IslandMode) -> CGRect { rect(for: mode) }

    /// The rectangles that take the mouse in `mode` while shown: the shape only. Beside it nothing
    /// is drawn and a click goes through to the menus and status icons.
    func interactiveRects(mode: IslandMode, shown: Bool = true) -> [CGRect] {
        guard shown else { return [] }
        return visibleRects(for: mode)
    }

    /// Hit test (spec 6.6 item 2).
    func acceptsMouse(_ point: CGPoint, mode: IslandMode, shown: Bool = true) -> Bool {
        interactiveRects(mode: mode, shown: shown).contains { $0.contains(point) }
    }

    /// `rect` in the coordinates of a view filling `window` (origin top-left, as SwiftUI draws).
    static func local(_ rect: CGRect, in window: CGRect) -> CGRect {
        CGRect(x: rect.minX - window.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The expanded Island's rows and the height each is drawn at (V4): the one source for both the
/// shape's height (the controller) and the view's layout (`IslandExpandedContent` frames every
/// row at exactly this height, with exactly these gaps). Text rows carry heights measured from the
/// fonts that draw them (`IslandText.expandedLayout`), so nothing is a hand-summed estimate.
struct IslandExpandedLayout: Sendable, Equatable {
    /// Where the content starts: the bottom of the menu bar band (0 for the pill).
    var topInset: CGFloat
    /// The header: the symbol's circle, or the title over its subtitle or wrapped message,
    /// whichever is taller.
    var header: CGFloat
    /// The face's extra line (adapter, draw, cycles, health), when it has one.
    var extraLine: CGFloat?
    /// A level bar.
    var bar = false
    /// The menu bar readout that moved to the Island, when it shows here.
    var readoutLine: CGFloat?
    /// Other running activities, at most `maxTrayRows`.
    var trayRows = 0
    /// The row of buttons.
    var actions = false
    /// A notice is as tall as its content; anything else at least `expandedMinHeight`.
    var isNotice = false

    private typealias C = IslandConstants

    /// The rows under the header, top to bottom, each after one `expandedGap`.
    var rowHeights: [CGFloat] {
        var rows: [CGFloat] = []
        if let extraLine { rows.append(extraLine) }
        if bar { rows.append(C.expandedBarHeight) }
        if let readoutLine { rows.append(readoutLine) }
        let tray = min(max(trayRows, 0), C.maxTrayRows)
        if tray > 0 { rows.append(CGFloat(tray) * C.trayRowHeight) }
        if actions { rows.append(C.expandedActionsHeight) }
        return rows
    }

    /// What the content takes, top of the screen to the bottom padding.
    var contentHeight: CGFloat {
        topInset + C.expandedTopPadding + header + rowHeights.reduce(0) { $0 + C.expandedGap + $1 } + C.expandedPadding
    }

    /// The expanded shape's height: the content, whole points, within the limits.
    var height: CGFloat {
        let floor = isNotice ? 0 : C.expandedMinHeight
        return min(max(contentHeight.rounded(.up), floor), C.expandedMaxHeight)
    }

    /// Width a notice's message wraps in: the shape less its insets, the symbol and its gap.
    static func messageWidth(shapeWidth: CGFloat, ear: CGFloat) -> CGFloat {
        max(80, shapeWidth - 2 * (ear + C.expandedPadding) - C.expandedSymbolFrame - C.expandedSymbolSpacing)
    }
}
