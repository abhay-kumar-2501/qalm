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
    /// Opened by hover or click. `neck`: how far the collapsed shape it opened from reaches past
    /// the notch, so inside the menu bar band the open shape still covers it (B6) and a pointer
    /// resting on a wing stays inside.
    case expanded(height: CGFloat, neck: IslandNeck = .notch)

    /// Equal wings of `wing` points each, the symbol left and the value right.
    static func wings(wing: CGFloat, strip: CGFloat) -> IslandMode {
        .wings(IslandWings(left: wing, right: wing, strip: strip))
    }

    var isExpanded: Bool { if case .expanded = self { true } else { false } }
    var isClosed: Bool { self == .closed }
}

/// How far the part of the expanded Island inside the menu bar band reaches past the notch's left
/// and right edges: the collapsed shape's own reach ("the notch or wing width", B6), else the open
/// shape's ear where the measured free room allows it (none beside an unknown or crowded side).
struct IslandNeck: Sendable, Equatable {
    var left: CGFloat
    var right: CGFloat

    static let notch = IslandNeck(left: 0, right: 0)
}

/// The geometry-level state, for diagnostics and the hit-test tests.
enum IslandVisualState: Sendable, CaseIterable {
    case idle, live, peek, expanded

    init(_ mode: IslandMode) {
        switch mode {
        case .closed: self = .idle
        case .wings: self = .live
        case .below: self = .peek
        case .expanded: self = .expanded
        }
    }
}

/// What the SwiftUI shape animates to: its bounding size (top edge on the top of the screen on a
/// notched display), its radii and whether it casts a shadow.
struct IslandShapeSpec: Sendable, Equatable {
    var size: CGSize
    /// The concave ear at the top-left corner (convex top corners for the pill).
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// True on a notched display: the top corners flare outward into the menu bar.
    var concaveTop: Bool
    var shadow: Bool
    /// The shape's center less the notch's center: non-zero for unequal wings.
    var centerOffset: CGFloat = 0
    /// The part inside the menu bar band when the shape is wider below it, in the shape's own
    /// coordinates (origin top-left; the expanded Island keeps to the notch or the wings inside
    /// the band, B6). Nil: one width throughout.
    var neck: CGRect?
    /// The ear at the top-right corner when it differs from the left one (a side with no wing
    /// and little room, V2); nil: the same as `topRadius`.
    var topRadiusRight: CGFloat?
    /// The shadow (and the edge stroke) are drawn only below this line, in the shape's own
    /// coordinates: the bottom of the menu bar band, so nothing is drawn in the band beside the
    /// neck, where a click must reach the menu bar (S1, V8). 0 for the pill, under the band.
    var shadowTop: CGFloat = 0

    /// The top-right ear.
    var rightTopRadius: CGFloat { topRadiusRight ?? topRadius }
}

/// Pure geometry of one display's Island: one continuous black shape whose top edge is the top of
/// the screen and which contains the notch, in every mode; and the panel frame and hit rule C13
/// rests on: the panel is an exact rectangle that is the visible shape's bounding box (plus room
/// for the shadow under an expanded shape), so a menu bar click outside the Island is never taken,
/// and while nothing happens that rectangle is exactly the notch, where macOS draws nothing.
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
        func around(side: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: notch.minX - side, y: top - height, width: notch.width + 2 * side, height: height)
        }
        switch mode {
        case .closed:
            return notch
        case .wings(let wings):
            return CGRect(x: notch.minX - wings.left - wings.leftEar, y: top - notch.height - wings.strip,
                          width: notch.width + wings.left + wings.right + wings.leftEar + wings.rightEar,
                          height: notch.height + wings.strip)
        case .below(let ear):
            return around(side: ear, height: notch.height + IslandConstants.belowStrip)
        case .expanded(let height, _):
            return around(side: expandedSide, height: max(height, notch.height))
        }
    }

    private func pillRect(for mode: IslandMode) -> CGRect {
        let pill = self.pill ?? .zero
        guard case .expanded(let height, _) = mode else { return pill }
        let width = min(IslandConstants.pillExpandedWidth, frame.width)
        return CGRect(x: (frame.midX - width / 2).rounded(.down), y: pill.maxY - height, width: width, height: height)
    }

    func shape(for mode: IslandMode) -> IslandShapeSpec {
        let size = rect(for: mode).size
        guard notch != nil else {
            let radius = mode.isExpanded ? IslandConstants.openBottomRadius : IslandConstants.pillHeight / 2
            return IslandShapeSpec(size: size, topRadius: radius, bottomRadius: radius, concaveTop: false,
                                   shadow: mode.isExpanded)
        }
        switch mode {
        case .closed:
            return IslandShapeSpec(size: size, topRadius: IslandConstants.closedTopRadius,
                                   bottomRadius: IslandConstants.closedBottomRadius, concaveTop: true, shadow: false)
        case .wings(let wings):
            let bounds = self.rect(for: mode)
            return IslandShapeSpec(size: size, topRadius: wings.leftEar,
                                   bottomRadius: IslandConstants.peekBottomRadius, concaveTop: true, shadow: false,
                                   centerOffset: bounds.midX - (notch?.midX ?? bounds.midX),
                                   topRadiusRight: wings.rightEar == wings.leftEar ? nil : wings.rightEar)
        case .below(let ear):
            return IslandShapeSpec(size: size, topRadius: ear, bottomRadius: IslandConstants.peekBottomRadius,
                                   concaveTop: true, shadow: false)
        case .expanded:
            return IslandShapeSpec(size: size, topRadius: IslandConstants.openTopRadius,
                                   bottomRadius: IslandConstants.openBottomRadius, concaveTop: true, shadow: true,
                                   neck: localNeck(mode), shadowTop: min(size.height, neckHeight))
        }
    }

    /// Inside the menu bar band the expanded shape keeps to the notch, or to the wings it opened
    /// from, so menus and status icons beside it stay uncovered and clickable; it widens only below
    /// the band (B6). Global AppKit coordinates; nil when the shape is too short for a neck.
    /// Height of the expanded shape's part inside the menu bar band (the band, at least the notch).
    var neckHeight: CGFloat { max(bandHeight, notch?.height ?? 0) }

    /// Where the expanded content starts (the bottom of the band; 0 for the pill), its side ear
    /// and the open shape's width: the inputs of `IslandExpandedLayout`, the same for the
    /// controller and the view.
    var expandedTopInset: CGFloat { notch == nil ? 0 : neckHeight }
    var expandedEar: CGFloat { notch == nil ? 0 : IslandConstants.openTopRadius }
    var expandedShapeWidth: CGFloat { rect(for: .expanded(height: IslandConstants.expandedMinHeight)).width }

    func expandedNeck(_ mode: IslandMode) -> CGRect? {
        guard case .expanded(let height, let reach) = mode, let notch else { return nil }
        let ear = IslandConstants.openTopRadius
        guard height > neckHeight + ear else { return nil }
        let body = rect(for: mode)
        // Exactly the measured reach: no minimum ear past it, which would lie on a menu title or a
        // status item beside a crowded notch.
        let minX = max(body.minX, notch.minX - reach.left)
        let maxX = min(body.maxX, notch.maxX + reach.right)
        return CGRect(x: minX, y: body.maxY - neckHeight, width: maxX - minX, height: neckHeight)
    }

    /// The neck in the shape's own coordinates (origin top-left).
    private func localNeck(_ mode: IslandMode) -> CGRect? {
        guard let neck = expandedNeck(mode) else { return nil }
        let body = rect(for: mode)
        return CGRect(x: neck.minX - body.minX, y: 0, width: neck.width, height: neck.height)
    }

    /// What the visible shape covers in `mode` (global AppKit): the bounding rectangle, or the
    /// neck and the body below it for the expanded shape. The pointer's tracking areas follow it.
    func visibleRects(for mode: IslandMode) -> [CGRect] {
        let rect = self.rect(for: mode)
        guard let neck = expandedNeck(mode) else { return [rect] }
        return [neck, CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - neck.height)]
    }

    /// The panel frame for `mode`: the shape's bounding rectangle, plus room for the shadow
    /// under an expanded shape (never beside it in the menu bar band).
    func panelFrame(for mode: IslandMode) -> CGRect {
        let rect = rect(for: mode)
        guard mode.isExpanded else { return rect }
        let margin = IslandConstants.shadowMargin
        if notch == nil {
            // Below the band: the shadow may have room on every side but the top.
            return CGRect(x: rect.minX - margin, y: rect.minY - margin, width: rect.width + 2 * margin,
                          height: rect.height + margin)
        }
        return CGRect(x: rect.minX, y: rect.minY - margin, width: rect.width, height: rect.height + margin)
    }

    /// The rectangles that take the mouse in `mode` while shown: the panel frame, less the band
    /// beside the expanded shape's neck, where nothing is drawn and a click goes through to the
    /// menus and status icons (the panel's hit test returns nothing there). The shadow room under
    /// an expanded shape is drawn (its shadow), so a click there lands on the panel, which takes it
    /// and does nothing (`IslandRootView.hitTest`, nit 7).
    func interactiveRects(mode: IslandMode, shown: Bool = true) -> [CGRect] {
        guard shown else { return [] }
        let panel = panelFrame(for: mode)
        guard let neck = expandedNeck(mode) else { return [panel] }
        return [neck, CGRect(x: panel.minX, y: panel.minY, width: panel.width, height: neck.minY - panel.minY)]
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
