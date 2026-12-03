import CoreGraphics
import Foundation
import QalmCore

/// One on-screen window from `CGWindowListCopyWindowInfo`. Bounds are CoreGraphics global
/// coordinates (origin top-left of the primary display). The window number stays an `Int`: our
/// own status items report numbers such as 4294967296 that do not fit `CGWindowID`.
struct IslandWindowInfo: Sendable, Equatable {
    var number: Int
    var layer: Int
    var bounds: CGRect
    var ownerPID: Int32
    var ownerName: String?
}

/// Free menu bar span either side of the notch, and the wing widths that follow (spec 6.2).
enum MenuBarOccupancy {
    /// `CGWindowLevelForKey(.statusWindow)`: every status item is a window at this layer (on
    /// macOS 26 all owned by Control Center, third-party items included; verified on day 1).
    static let statusItemLayer = 25

    // MARK: Coordinates

    /// CoreGraphics (top-left origin) to AppKit (bottom-left origin), both global.
    static func appKitRect(fromCG rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// AppKit (bottom-left origin) to CoreGraphics (top-left origin), both global.
    static func cgRect(fromAppKit rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Spans

    /// Status-item rectangles (AppKit coordinates) among `windows`.
    static func statusItemRects(_ windows: [IslandWindowInfo], primaryHeight: CGFloat) -> [CGRect] {
        windows.filter { $0.layer == statusItemLayer && !$0.bounds.isEmpty }
            .map { appKitRect(fromCG: $0.bounds, primaryHeight: primaryHeight) }
    }

    /// Right free span: leftmost status item right of the notch, in this display's band, minus the
    /// notch's right edge. Nil (unknown) when no status item could be read there.
    static func rightSpan(notch: CGRect, band: CGRect, statusItems: [CGRect]) -> CGFloat? {
        let candidates = statusItems.filter { item in
            let overlap = item.intersection(band)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0 && item.minX >= notch.maxX - 0.5
        }
        guard let leftmost = candidates.map(\.minX).min() else { return nil }
        return max(0, leftmost - notch.maxX)
    }

    /// Left free span: the notch's left edge minus the right edge of the frontmost app's last menu
    /// title (AppKit x). Nil (unknown) when the title could not be read.
    static func leftSpan(notch: CGRect, lastMenuTitleMaxX: CGFloat?) -> CGFloat? {
        guard let maxX = lastMenuTitleMaxX else { return nil }
        return max(0, notch.minX - maxX)
    }

    // MARK: Full screen (6.3)

    /// True when the frontmost app owns a layer-0 window whose bounds equal the display's full
    /// frame (CoreGraphics coordinates): a game or player covering the screen without a full-screen Space.
    static func coversDisplay(_ windows: [IslandWindowInfo], frontmostPID: Int32?, displayCG: CGRect) -> Bool {
        guard let pid = frontmostPID else { return false }
        return windows.contains { window in
            window.layer == 0 && window.ownerPID == pid
                && abs(window.bounds.minX - displayCG.minX) <= 0.5 && abs(window.bounds.minY - displayCG.minY) <= 0.5
                && abs(window.bounds.width - displayCG.width) <= 0.5 && abs(window.bounds.height - displayCG.height) <= 0.5
        }
    }
}

/// Whether a display's menu bar is on screen, and if not, why (round 2, A and the lead's ruling).
enum MenuBarState: Sendable, Equatable {
    case shown
    /// Hidden by the "automatically hide the menu bar" setting on a normal desktop: live and
    /// ongoing activities still show and hover works; only idle faces hide.
    case autoHidden
    /// A full-screen Space or a game covering the display: live activities only, never auto-open.
    case fullScreen

    var isHidden: Bool { self != .shown }
}

/// The one "menu bar hidden" signal per display (round 2, A), shared by the Island and the menu
/// bar readout's ladder so both agree on full screen.
///
/// The menu bar is hidden on a display when no menu bar window (layer 24) and no status item
/// (layer 25) is on screen along the display's top edge, or when the frontmost app covers the
/// whole display. An empty window list (nothing could be read) never counts as hidden. A hidden bar
/// is "auto-hidden" when the user set it to hide and the frontmost app is not filling the display;
/// otherwise it is full screen.
enum MenuBarPresence {
    /// `CGWindowLevelForKey(.mainMenuWindow)`: the menu bar itself.
    static let menuBarLayer = 24

    static func state(windows: [IslandWindowInfo], displayCG: CGRect, frontmostPID: Int32?,
                      autoHides: Bool) -> MenuBarState {
        guard !windows.isEmpty else { return .shown }
        if MenuBarOccupancy.coversDisplay(windows, frontmostPID: frontmostPID, displayCG: displayCG) { return .fullScreen }
        let topEdge = CGRect(x: displayCG.minX, y: displayCG.minY, width: displayCG.width, height: 2)
        let barShown = windows.contains { window in
            (window.layer == menuBarLayer || window.layer == MenuBarOccupancy.statusItemLayer)
                && !window.bounds.isEmpty && window.bounds.intersects(topEdge)
        }
        if barShown { return .shown }
        if autoHides, !frontmostFills(windows, frontmostPID: frontmostPID, displayCG: displayCG) { return .autoHidden }
        return .fullScreen
    }

    static func isHidden(windows: [IslandWindowInfo], displayCG: CGRect, frontmostPID: Int32?) -> Bool {
        state(windows: windows, displayCG: displayCG, frontmostPID: frontmostPID, autoHides: false).isHidden
    }

    /// The frontmost app has a window spanning the display's width and (but for a notch band at
    /// most) its height: what a full-screen app looks like on the notch display.
    static func frontmostFills(_ windows: [IslandWindowInfo], frontmostPID: Int32?, displayCG: CGRect) -> Bool {
        guard let pid = frontmostPID else { return false }
        return windows.contains { window in
            window.layer == 0 && window.ownerPID == pid
                && window.bounds.minX <= displayCG.minX + 0.5 && window.bounds.maxX >= displayCG.maxX - 0.5
                && window.bounds.maxY >= displayCG.maxY - 0.5 && window.bounds.height >= displayCG.height - 40
        }
    }

    /// "Automatically hide and show the menu bar: Always" (the global `_HIHideMenuBar` default),
    /// read only.
    static func userAutoHidesMenuBar() -> Bool {
        UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["_HIHideMenuBar"] as? Bool ?? false
    }
}

/// Reads the shared signal live (`CGWindowListCopyWindowInfo`, one read per call). Called only
/// on events (a visibility check, a Space change); nothing polls.
@MainActor protocol MenuBarPresenceReading: AnyObject {
    /// Whether the menu bar is hidden (for any reason) on the display whose AppKit frame is `displayFrame`.
    func isMenuBarHidden(displayFrame: CGRect) -> Bool
}

@MainActor final class LiveMenuBarPresence: MenuBarPresenceReading {
    private let system = LiveIslandSystem()

    func isMenuBarHidden(displayFrame: CGRect) -> Bool {
        let displayCG = MenuBarOccupancy.cgRect(fromAppKit: displayFrame, primaryHeight: system.primaryScreenHeight)
        return MenuBarPresence.state(windows: system.windowList(), displayCG: displayCG, frontmostPID: system.frontmostPID,
                                     autoHides: system.menuBarAutoHides).isHidden
    }
}

/// What the collapsed Island wants to show beside the notch, measured with the font it is drawn
/// in: the symbol (`left`), the value with its detail and badges at the wing size (`right`) and at
/// the smallest size (`compactRight`), and whether a level bar goes under the notch.
struct IslandWingContent: Sendable, Equatable {
    var left: CGFloat
    var right: CGFloat
    var compactRight: CGFloat
    var bar: Bool

    init(left: CGFloat, right: CGFloat, compactRight: CGFloat? = nil, bar: Bool) {
        self.left = left
        self.right = right
        self.compactRight = min(compactRight ?? right, right)
        self.bar = bar
    }
}

/// The wings of a collapsed Island: each side's width (content plus padding; 0 = only the ear),
/// what sits where, and whether the value is drawn at the smallest size.
struct IslandWings: Sendable, Equatable {
    enum Layout: Sendable, Equatable {
        /// The symbol in the left wing, the value in the right one.
        case split
        /// Symbol and value together in the right wing (no room on the left).
        case right
        /// Symbol and value together in the left wing (no room on the right).
        case left
        /// The symbol alone, in the left wing (`onLeft`) or the right one.
        case symbol(onLeft: Bool)
    }

    var left: CGFloat
    var right: CGFloat
    var strip: CGFloat
    var layout: Layout
    var compact: Bool

    init(left: CGFloat, right: CGFloat, strip: CGFloat, layout: Layout = .split, compact: Bool = false) {
        self.left = left
        self.right = right
        self.strip = strip
        self.layout = layout
        self.compact = compact
    }

    /// Value font size for this layout.
    var fontSize: CGFloat { compact ? IslandConstants.minimumFontSize : IslandConstants.wingFontSize }
}

/// Picks the collapsed mode (spec 6.2 drop rules, round 2 H): compact wings along the bezel first
/// (equal while both sides have room, asymmetric when one side has less), the text shrunk before anything falls back; the strip
/// under the notch only when not even the symbol alone fits, and never for an idle face (the menu
/// bar readout or a pinned metric), which stays closed and shows in the expanded Island instead.
enum IslandPlanner {
    /// A wing's width for `content` points of content: plus padding, whole points, at least the
    /// minimum wing. Never capped here: a wing wider than `maximumWing` is not a candidate at all,
    /// so content is never clipped by a wing that only looked as if it fit.
    static func wing(_ content: CGFloat) -> CGFloat {
        max((content + 2 * IslandConstants.wingPadding).rounded(.up), IslandConstants.minimumWing)
    }

    /// Free room one side of the notch: `span − 8`. An unknown span counts as 44 pt: room for a
    /// symbol, never for text (the controller resolves an unknown right span from the display).
    static func available(_ span: CGFloat?) -> CGFloat {
        max(0, (span ?? IslandConstants.unknownSpan) - IslandConstants.occupancyMargin)
    }

    static func collapsedMode(_ content: IslandWingContent, leftSpan: CGFloat?, rightSpan: CGFloat?,
                              idle: Bool = false) -> IslandMode {
        let ear = IslandConstants.peekTopRadius
        let leftRoom = available(leftSpan)
        let rightRoom = available(rightSpan)
        let strip = content.bar ? IslandConstants.barStrip : 0
        func fits(_ left: CGFloat, _ right: CGFloat) -> Bool {
            left <= IslandConstants.maximumWing && right <= IslandConstants.maximumWing
                && left + ear <= leftRoom && right + ear <= rightRoom
        }
        let gap = IslandConstants.symbolGap
        var candidates: [IslandWings] = []
        let hasValue = content.right > 0
        if hasValue {
            var split: [IslandWings] = []
            var right: [IslandWings] = []
            var left: [IslandWings] = []
            for compact in [false, true] {
                let value = compact ? content.compactRight : content.right
                // Equal wings when both sides have room for the wider one; else each its own width.
                let equal = wing(max(content.left, value))
                split.append(IslandWings(left: equal, right: equal, strip: strip, layout: .split, compact: compact))
                split.append(IslandWings(left: wing(content.left), right: wing(value), strip: strip, layout: .split,
                                         compact: compact))
                let both = wing(content.left + gap + value)
                right.append(IslandWings(left: 0, right: both, strip: strip, layout: .right, compact: compact))
                left.append(IslandWings(left: both, right: 0, strip: strip, layout: .left, compact: compact))
            }
            // Unknown left room (no Accessibility read): keep the left side to the ear when the
            // right side can hold everything.
            candidates = leftSpan == nil ? right + split + left : split + right + left
        }
        if !idle {
            candidates.append(IslandWings(left: wing(content.left), right: 0, strip: strip, layout: .symbol(onLeft: true)))
            candidates.append(IslandWings(left: 0, right: wing(content.left), strip: strip, layout: .symbol(onLeft: false)))
        }
        if let pick = candidates.first(where: { fits($0.left, $0.right) }) { return .wings(pick) }
        if idle { return .closed }
        return .below(ear: min(ear, leftRoom, rightRoom).rounded(.down))
    }
}
