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

/// What the collapsed Island wants to show beside the notch: the widths of its left content (a
/// symbol) and right content (a value), measured, and whether a level bar goes under the notch.
struct IslandWingContent: Sendable, Equatable {
    var left: CGFloat
    var right: CGFloat
    var bar: Bool
}

/// Picks the collapsed mode (spec 6.2 drop rules, with symmetric wings): equal wings centred on the
/// notch when both sides have room for the wider content, otherwise a strip under the notch.
enum IslandPlanner {
    /// One wing's width for `content`: the wider side plus padding, in whole points, 26 to 116.
    static func wing(for content: IslandWingContent) -> CGFloat {
        let wanted = (max(content.left, content.right) + 2 * IslandConstants.wingPadding).rounded(.up)
        return min(max(wanted, IslandConstants.minimumWing), IslandConstants.maximumWing)
    }

    /// Free room one side of the notch: `span − 8`, an unknown span counting as 44 pt.
    static func available(_ span: CGFloat?) -> CGFloat {
        max(0, (span ?? IslandConstants.unknownSpan) - IslandConstants.occupancyMargin)
    }

    static func collapsedMode(_ content: IslandWingContent, leftSpan: CGFloat?, rightSpan: CGFloat?) -> IslandMode {
        let wing = wing(for: content)
        let room = min(available(leftSpan), available(rightSpan))
        if wing + IslandConstants.peekTopRadius <= room {
            return .wings(wing: wing, strip: content.bar ? IslandConstants.barStrip : 0)
        }
        return .below(ear: min(IslandConstants.peekTopRadius, room).rounded(.down))
    }
}
