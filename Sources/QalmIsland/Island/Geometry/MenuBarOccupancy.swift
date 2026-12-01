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

    /// `min(wanted, span − 8)`, an unknown span counting as 44 pt; nil when under 24 pt (not drawn).
    static func wingWidth(wanted: CGFloat, span: CGFloat?) -> CGFloat? {
        let width = min(wanted, (span ?? IslandConstants.unknownSpan) - IslandConstants.occupancyMargin)
        return width >= IslandConstants.minimumWing ? width : nil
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

/// What a wing draws.
enum WingRole: Sendable, Equatable {
    /// The idle glyph, the primary's glyph (left) or its readout (right).
    case content
    /// Only the primary's badge dot: the other wing had no room (6.2 drop rules).
    case badgeDot
}

struct Wing: Sendable, Equatable {
    var width: CGFloat
    var role: WingRole
}

/// The wings for one display after the drop rules of 6.2.
struct WingPlan: Sendable, Equatable {
    var left: Wing?
    var right: Wing?
    /// The primary moved to the Peek tab.
    var peek: Bool

    static let none = WingPlan(left: nil, right: nil, peek: false)

    /// Widths the wings window must reserve beside the notch.
    var leftWidth: CGFloat { left?.width ?? 0 }
    var rightWidth: CGFloat { right?.width ?? 0 }
}

enum WingPlanner {
    /// What the wings would like to show.
    enum Content: Sendable, Equatable {
        /// Idle glyphs; nil where a wing has none configured.
        case idle(leftWanted: CGFloat?, rightWanted: CGFloat?)
        /// A primary activity: its glyph left, its readout right.
        case live(IslandClass, leftWanted: CGFloat, rightWanted: CGFloat)
    }

    /// The drop rules: an idle glyph that does not fit is dropped; a transient (or urgent)
    /// activity that does not fit moves to the Peek tab; an ongoing one keeps only its badge dot on
    /// the wing that fits, or goes to the Peek tab if neither does.
    static func plan(_ content: Content, leftSpan: CGFloat?, rightSpan: CGFloat?) -> WingPlan {
        switch content {
        case .idle(let leftWanted, let rightWanted):
            let left = leftWanted.flatMap { MenuBarOccupancy.wingWidth(wanted: $0, span: leftSpan) }
            let right = rightWanted.flatMap { MenuBarOccupancy.wingWidth(wanted: $0, span: rightSpan) }
            return WingPlan(left: left.map { Wing(width: $0, role: .content) },
                            right: right.map { Wing(width: $0, role: .content) }, peek: false)
        case .live(let cls, let leftWanted, let rightWanted):
            let left = MenuBarOccupancy.wingWidth(wanted: leftWanted, span: leftSpan)
            let right = MenuBarOccupancy.wingWidth(wanted: rightWanted, span: rightSpan)
            if let left, let right {
                return WingPlan(left: Wing(width: left, role: .content), right: Wing(width: right, role: .content), peek: false)
            }
            guard cls == .ongoing else { return WingPlan(left: nil, right: nil, peek: true) }
            let dot = IslandConstants.minimumWing
            if right != nil { return WingPlan(left: nil, right: Wing(width: dot, role: .badgeDot), peek: false) }
            if left != nil { return WingPlan(left: Wing(width: dot, role: .badgeDot), right: nil, peek: false) }
            return WingPlan(left: nil, right: nil, peek: true)
        }
    }

    /// Approximate width of one monospaced readout character in the collapsed wing.
    static let readoutCharacterWidth: CGFloat = 8
    /// Inner padding of a wing (both sides together).
    static let wingPadding: CGFloat = 16
    /// Room for one badge dot and its gap.
    static let badgeSlot: CGFloat = IslandConstants.badgeDiameter + 4

    /// Wanted width of the right wing for a readout, an `×N` counter and badge dots, 24 to 120 pt.
    @MainActor static func wantedRightWidth(_ readout: ActivityReadout, count: Int, badges: Int) -> CGFloat {
        var width: CGFloat
        switch readout {
        case .none: width = 0
        case .text(let text): width = CGFloat(min(text.count, Activity.maxReadoutCharacters)) * readoutCharacterWidth
        case .level: width = HUDBarGauge.totalWidth
        case .countdown, .stopwatch: width = 7 * readoutCharacterWidth   // "1:04:12"
        }
        if count > 1 { width += CGFloat("×\(count)".count + 1) * readoutCharacterWidth }
        width += CGFloat(min(badges, IslandConstants.maxBadges)) * badgeSlot
        return min(max(width + wingPadding, IslandConstants.minimumWing), IslandConstants.activityWingWantedMax)
    }

    /// Wanted width of the left wing for a glyph.
    static var wantedLeftWidth: CGFloat { IslandConstants.idleWingWanted }
}
