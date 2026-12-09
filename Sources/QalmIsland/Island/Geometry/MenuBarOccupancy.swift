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
    /// `kCGWindowName`: macOS gives other apps' window names only with Screen Recording, so this
    /// is usually nil; on macOS 26 a status window's name says which item it is ("WiFi", "Clock",
    /// "Item-0", the privacy indicator's own).
    var name: String? = nil
    /// The owner's bundle identifier, read for status windows only (from the PID).
    var ownerBundleID: String? = nil
}

/// What a menu bar status window is, for the never-cover rules (design spec 6, PR 1b).
enum StatusItemKind: Sendable, Equatable {
    /// The microphone, camera, screen recording or location indicator: never covered, in any state.
    case privacyIndicator
    /// Control Center, the clock, Wi-Fi and the other system items, and any item qalm cannot tell
    /// apart (no window name without Screen Recording): never covered, in any state.
    case system
    /// An app's own item: may be covered only by the 3-second event bar.
    case thirdParty
}

/// One status window in the menu bar (AppKit coordinates) and what it is.
struct IslandStatusItem: Sendable, Equatable {
    var rect: CGRect
    var kind: StatusItemKind
}

/// Tells system status windows, privacy indicators and apps' items apart from the window list
/// alone: no Accessibility, read-only. Read on macOS 26 (MacBook Air, CGWindowListCopyWindowInfo):
/// every status item, third-party ones included, is a layer-25 window owned by Control Center
/// ("com.apple.controlcenter"); its window name, when readable, is the item's ("BentoBox-0",
/// "Clock", "WiFi", "Battery", "Sound", "FocusModes", "NowPlaying", "Siri") or, for an app's item,
/// the name it chose ("Amphetamine") or "Item-N". The privacy indicator's owner and name were not
/// on screen when read (nothing was recording); public tooling names it "AudioVideoModule" in
/// Control Center, and screen recording's item belongs to screencaptureui. So: a privacy-looking
/// name or that owner is the indicator; a system owner's unnamed window is treated as system
/// (never covered); a system owner's "Item-N" or unknown name, or a window an app owns itself, is
/// third-party.
enum StatusItemClassifier {
    /// Owners whose status windows are the system's (bundle identifiers, then process names for a
    /// window whose owner's bundle could not be read).
    static let systemOwnerBundles: Set<String> = [
        "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.screencaptureui", "com.apple.Spotlight",
        "com.apple.TextInputMenuAgent", "com.apple.TextInputSwitcher", "com.apple.WindowManager",
    ]
    static let systemOwnerNames: Set<String> = [
        "Control Center", "ControlCenter", "SystemUIServer", "screencaptureui", "Spotlight", "TextInputMenuAgent",
        "Window Server", "WindowManager",
    ]
    /// Owners whose status window is always a privacy indicator (screen recording's stop item).
    static let privacyOwners: Set<String> = ["com.apple.screencaptureui", "screencaptureui"]
    /// Fragments of a privacy indicator's window name (lowercased).
    static let privacyNameFragments = ["audiovideo", "privacy", "recording", "screencapture", "location",
                                       "microphone", "camera", "facetime", "sensorindicator"]
    /// Names of the system's own items (lowercased prefixes).
    static let systemNamePrefixes = [
        "bentobox", "clock", "wifi", "battery", "sound", "focusmodes", "nowplaying", "siri", "spotlight",
        "display", "bluetooth", "airdrop", "screenmirroring", "keyboardbrightness", "userswitcher", "textinput",
        "accessibility", "hearing", "stagemanager", "vpn", "timemachine", "weather", "musicrecognition",
        "controlcenter", "menubar",
    ]

    /// An unknown owner (neither bundle nor name read) counts as the system's: never covered.
    static func isSystemOwner(_ window: IslandWindowInfo) -> Bool {
        if let bundle = window.ownerBundleID { return systemOwnerBundles.contains(bundle) || bundle.hasPrefix("com.apple.") }
        guard let name = window.ownerName else { return true }
        return systemOwnerNames.contains(name)
    }

    /// "Item-0", "Item-12": what macOS 26 names an app's item hosted by Control Center.
    static func isAppItemName(_ name: String) -> Bool {
        guard name.hasPrefix("item-") else { return false }
        let digits = name.dropFirst(5)
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func kind(of window: IslandWindowInfo) -> StatusItemKind {
        let owner = window.ownerBundleID ?? window.ownerName ?? ""
        if privacyOwners.contains(owner) { return .privacyIndicator }
        let raw = window.name?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        // Compared without spaces and punctuation ("Wi-Fi", "Now Playing").
        let name = raw.filter { $0.isLetter || $0.isNumber }
        let system = isSystemOwner(window)
        guard system else { return .thirdParty }
        if privacyNameFragments.contains(where: name.contains) { return .privacyIndicator }
        // Only what is surely an app's item may go under the event bar: anything else a system
        // owner shows (no name, a known module, an unknown or new one) is never covered.
        return isAppItemName(raw) ? .thirdParty : .system
    }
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
        statusItems(windows, primaryHeight: primaryHeight).map(\.rect)
    }

    /// Status items (AppKit coordinates) among `windows`, each with what it is.
    static func statusItems(_ windows: [IslandWindowInfo], primaryHeight: CGFloat) -> [IslandStatusItem] {
        windows.filter { $0.layer == statusItemLayer && !$0.bounds.isEmpty }
            .map { IslandStatusItem(rect: appKitRect(fromCG: $0.bounds, primaryHeight: primaryHeight),
                                    kind: StatusItemClassifier.kind(of: $0)) }
    }

    /// The clearance kept from an item of `kind`: a privacy indicator a few points (the spring's
    /// overshoot is under 1.3 pt), any other item the usual margin.
    static func clearance(_ kind: StatusItemKind) -> CGFloat {
        kind == .privacyIndicator ? IslandConstants.indicatorClearance : IslandConstants.occupancyMargin
    }

    /// The never-cover spans of one display (design spec 6): how far past each notch edge the
    /// Island may reach, expressed as spans the planner's `room` turns into room (it takes off
    /// `occupancyMargin`), so a privacy indicator ends up `indicatorClearance` away and any other
    /// item `occupancyMargin` away. Nil: nothing to keep clear on that side (or nothing read).
    ///
    /// - `coverThirdParty`: the 3-second event bar may run over apps' items; nothing else may.
    /// - `privacyActive`: a microphone, camera or call is on, so macOS shows (or is about to show)
    ///   its indicator. Until a privacy indicator is seen on that side, the room also leaves out
    ///   `indicatorReserve` before the first item, so the wings give way in the same frame the
    ///   activity shows, before the window list has the indicator.
    static func neverCoverSpans(notch: CGRect, band: CGRect, items: [IslandStatusItem], coverThirdParty: Bool,
                                privacyActive: Bool) -> (left: CGFloat?, right: CGFloat?) {
        let margin = IslandConstants.occupancyMargin
        var left: CGFloat?
        var right: CGFloat?
        var leftmostRight: CGFloat?
        var indicatorRight = false
        for item in items {
            let overlap = item.rect.intersection(band)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            // An item wholly behind the notch is not on screen to cover (macOS hides it there).
            if item.rect.minX >= notch.minX - 0.5, item.rect.maxX <= notch.maxX + 0.5 { continue }
            let onRight = item.rect.midX >= notch.midX
            if onRight {
                leftmostRight = min(leftmostRight ?? item.rect.minX, item.rect.minX)
                if item.kind == .privacyIndicator { indicatorRight = true }
            }
            if coverThirdParty, item.kind == .thirdParty { continue }
            let gap = onRight ? item.rect.minX - notch.maxX : notch.minX - item.rect.maxX
            let span = max(0, gap - clearance(item.kind) + margin)
            if onRight { right = min(right ?? span, span) } else { left = min(left ?? span, span) }
        }
        if privacyActive, !indicatorRight, let leftmostRight {
            // The indicator may push the items left of it closer: keep the usual margin.
            let gap = leftmostRight - IslandConstants.indicatorReserve - notch.maxX
            let span = max(0, gap)
            right = min(right ?? span, span)
        }
        return (left, right)
    }

    /// Right free span: leftmost status item reaching right of the notch, in this display's band,
    /// minus the notch's right edge (0 for an item that straddles the notch's edge). Nil (unknown)
    /// when no status item could be read there; the caller then counts no room at all.
    static func rightSpan(notch: CGRect, band: CGRect, statusItems: [CGRect]) -> CGFloat? {
        let candidates = statusItems.filter { item in
            let overlap = item.intersection(band)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0 && item.maxX > notch.maxX + 0.5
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
/// whole display. An empty window list (nothing could be read) never counts as hidden.
///
/// With "automatically hide the menu bar" on, the bar's momentary reveal (the pointer at the top
/// edge) is not a state change (S2): the display is auto-hidden, or full screen when the frontmost
/// app is in a full-screen Space. A display that never has a menu bar (displays share one set of
/// Spaces and it is not the primary one, N2) is shown unless a window covers it.
enum MenuBarPresence {
    /// `CGWindowLevelForKey(.mainMenuWindow)`: the menu bar itself.
    static let menuBarLayer = 24
    /// Every desktop-level window (the wallpaper, Finder's desktop icons) sits below this layer.
    static let desktopLayerCeiling = -2_147_483_000

    /// - Parameters:
    ///   - hasMenuBar: false for a display that never shows a menu bar (N2).
    ///   - focusedWindowFullScreen: the frontmost app's focused window's `AXFullScreen`, nil
    ///     without Accessibility (N1): tells a full-screen Space from a zoomed window.
    static func state(windows: [IslandWindowInfo], displayCG: CGRect, frontmostPID: Int32?,
                      autoHides: Bool, hasMenuBar: Bool = true, focusedWindowFullScreen: Bool? = nil) -> MenuBarState {
        guard !windows.isEmpty else { return .shown }
        if MenuBarOccupancy.coversDisplay(windows, frontmostPID: frontmostPID, displayCG: displayCG) { return .fullScreen }
        guard hasMenuBar else { return .shown }
        if autoHides {
            let fullScreen = fullScreenSpace(windows, frontmostPID: frontmostPID, displayCG: displayCG,
                                             focusedWindowFullScreen: focusedWindowFullScreen)
            return fullScreen ? .fullScreen : .autoHidden
        }
        return barOnScreen(windows, displayCG: displayCG) ? .shown : .fullScreen
    }

    static func isHidden(windows: [IslandWindowInfo], displayCG: CGRect, frontmostPID: Int32?) -> Bool {
        state(windows: windows, displayCG: displayCG, frontmostPID: frontmostPID, autoHides: false).isHidden
    }

    /// The menu bar or a status item is on screen along the display's top edge right now.
    static func barOnScreen(_ windows: [IslandWindowInfo], displayCG: CGRect) -> Bool {
        let topEdge = CGRect(x: displayCG.minX, y: displayCG.minY, width: displayCG.width, height: 2)
        return windows.contains { window in
            (window.layer == menuBarLayer || window.layer == MenuBarOccupancy.statusItemLayer)
                && !window.bounds.isEmpty && window.bounds.intersects(topEdge)
        }
    }

    /// The frontmost app is in a full-screen Space on this display, not merely zoomed (N1): its
    /// focused window reports `AXFullScreen` when Accessibility can say; otherwise a window
    /// filling the display and no desktop (the Dock's wallpaper window) on it.
    static func fullScreenSpace(_ windows: [IslandWindowInfo], frontmostPID: Int32?, displayCG: CGRect,
                                focusedWindowFullScreen: Bool?) -> Bool {
        let fills = frontmostFills(windows, frontmostPID: frontmostPID, displayCG: displayCG)
        if let focusedWindowFullScreen { return focusedWindowFullScreen && fills }
        return fills && !desktopOnScreen(windows, displayCG: displayCG)
    }

    /// The frontmost app has a window spanning the display's width and (but for a notch band at
    /// most) its height: what a full-screen app, or a zoomed one, looks like on the notch display.
    static func frontmostFills(_ windows: [IslandWindowInfo], frontmostPID: Int32?, displayCG: CGRect) -> Bool {
        guard let pid = frontmostPID else { return false }
        return windows.contains { window in
            window.layer == 0 && window.ownerPID == pid
                && window.bounds.minX <= displayCG.minX + 0.5 && window.bounds.maxX >= displayCG.maxX - 0.5
                && window.bounds.maxY >= displayCG.maxY - 0.5 && window.bounds.height >= displayCG.height - 40
        }
    }

    /// The Dock's wallpaper window covers this display: it is on screen on a desktop Space (a
    /// zoomed window leaves it there) and absent from a full-screen Space.
    static func desktopOnScreen(_ windows: [IslandWindowInfo], displayCG: CGRect) -> Bool {
        windows.contains { window in
            window.ownerName == "Dock" && window.layer < desktopLayerCeiling
                && abs(window.bounds.minX - displayCG.minX) <= 1 && abs(window.bounds.minY - displayCG.minY) <= 1
                && abs(window.bounds.width - displayCG.width) <= 1 && abs(window.bounds.height - displayCG.height) <= 1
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
    /// How many live presence readers this process has made; the test harness asserts it never moves.
    private(set) static var created = 0

    init() { Self.created += 1 }

    /// Whether the bar is off screen right now: the readout asks about its own item, so an
    /// auto-hidden bar that is showing counts as shown (the item can be crowded then).
    func isMenuBarHidden(displayFrame: CGRect) -> Bool {
        let displayCG = MenuBarOccupancy.cgRect(fromAppKit: displayFrame, primaryHeight: system.primaryScreenHeight)
        return MenuBarPresence.state(windows: system.windowList(), displayCG: displayCG, frontmostPID: system.frontmostPID,
                                     autoHides: false).isHidden
    }
}

/// One piece of a collapsed face (round 2 H, V1): what a wing draws. The seam the per-activity
/// faces plug into: a face names its leading and trailing piece and each piece's laid-out width
/// (`IslandWingContent`); the planner sizes the wings from those widths and `IslandWingsContent`
/// frames each piece at exactly that width, so a piece never outgrows the wing planned for it.
/// A new face (live level bars, a charge ring with text, a privacy dot and app name, a timer
/// ring) is a new case, its width and its view; the planner does not change.
enum IslandWingPiece: Sendable, Equatable {
    /// The face's SF Symbol, battery glyph or app icon (`IslandSymbolView`).
    case glyph
    /// The face's value, its detail under it and the privacy dots after it.
    case value
    /// The music face's level waveform in the player's color (`IslandWaveformView`), live from
    /// the audio meter or a labelled ambient animation, then the privacy dots.
    case waveform
}

/// What the collapsed Island wants to show beside the notch, measured with what draws it: the
/// leading piece (`left`), the trailing piece at the wing size (`right`) and at the smallest size
/// (`compactRight`), and whether a level bar goes under the notch.
struct IslandWingContent: Sendable, Equatable {
    var leading: IslandWingPiece = .glyph
    var trailing: IslandWingPiece = .value
    var left: CGFloat
    var right: CGFloat
    var compactRight: CGFloat
    var bar: Bool
    /// The leading piece's width at `IslandConstants.tightGlyphSize` (the tight symbol-only wing).
    var smallLeft: CGFloat

    init(left: CGFloat, right: CGFloat, compactRight: CGFloat? = nil, bar: Bool,
         leading: IslandWingPiece = .glyph, trailing: IslandWingPiece = .value, smallLeft: CGFloat? = nil) {
        self.leading = leading
        self.trailing = trailing
        self.smallLeft = min(smallLeft ?? left, left)
        self.left = left
        self.right = right
        self.compactRight = min(compactRight ?? right, right)
        self.bar = bar
    }

    /// The trailing piece's width at the wings' text size.
    func trailingWidth(compact: Bool) -> CGFloat { compact ? compactRight : right }

    /// The leading piece's width with its glyph drawn at `glyphSize`.
    func leadingWidth(glyphSize: CGFloat) -> CGFloat { glyphSize < IslandConstants.wingFontSize ? smallLeft : left }
}

/// The wings of a collapsed Island: one width for both sides (content plus padding), one ear,
/// what sits where, and whether the value is drawn at the smallest size. There is one `side`
/// value, so the two wings cannot differ (the one width rule, `IslandPlanner.symmetricSide`).
struct IslandWings: Sendable, Equatable {
    enum Layout: Sendable, Equatable {
        /// The symbol in the left wing, the value in the right one.
        case split
        /// The symbol alone, in the left wing (`onLeft`) or the right one; the other wing is the
        /// same width and empty, so the notch stays centered.
        case symbol(onLeft: Bool)
    }

    /// Each wing's width past the notch (before the ear).
    var side: CGFloat
    var strip: CGFloat
    var layout: Layout
    var compact: Bool
    /// The concave ear at each top-outer corner.
    var ear: CGFloat
    /// The size the glyph is drawn at, and the padding inside each wing (smaller in the tight
    /// symbol-only wing).
    var glyphSize: CGFloat
    var padding: CGFloat

    /// `left` and `right` are kept for the call sites that name both; the wider one is used for
    /// both sides (they are always equal from the planner).
    init(left: CGFloat, right: CGFloat, strip: CGFloat, layout: Layout = .split, compact: Bool = false,
         ear: CGFloat = IslandConstants.peekTopRadius,
         glyphSize: CGFloat = IslandConstants.wingFontSize, padding: CGFloat = IslandConstants.wingPadding) {
        self.side = max(left, right)
        self.strip = strip
        self.layout = layout
        self.compact = compact
        self.ear = ear
        self.glyphSize = glyphSize
        self.padding = padding
    }

    var left: CGFloat { side }
    var right: CGFloat { side }
    var leftEar: CGFloat { ear }
    var rightEar: CGFloat { ear }

    /// Value font size for this layout.
    var fontSize: CGFloat { compact ? IslandConstants.minimumFontSize : IslandConstants.wingFontSize }
}

/// The bezel-expanded bar: how far each side reaches past the notch (equal on both sides) and its
/// height (the notch's, plus at most 8 pt).
struct IslandBezel: Sendable, Equatable {
    var side: CGFloat
    var height: CGFloat
}

/// Picks the collapsed mode (spec 6.2 drop rules, round 2 H): equal wings along the bezel first
/// (glyph left, live element right; nothing uneven), the text shrunk before
/// anything falls back; the strip under the notch only when not even the symbol alone fits on
/// either side, and never for an idle face (the menu bar readout or a pinned metric), which stays
/// closed and shows in the expanded Island instead.
enum IslandPlanner {
    /// A wing's width for `content` points of content: plus padding, whole points, at least the
    /// minimum wing. Never capped here: a wing wider than `maximumWing` is not a candidate at all,
    /// so content is never clipped by a wing that only looked as if it fit.
    static func wing(_ content: CGFloat) -> CGFloat {
        max((content + 2 * IslandConstants.wingPadding).rounded(.up), IslandConstants.minimumWing)
    }

    /// Free room one side of the notch: the span less the margin. An unknown span (no
    /// Accessibility read of the menus, no status item read) is no room at all: a wing goes only
    /// where the free space is certain, never over a menu title or a status item.
    static func available(_ span: CGFloat?) -> CGFloat {
        guard let span else { return 0 }
        return max(0, span - IslandConstants.occupancyMargin)
    }

    /// A measured span's free room after the margin; nil when not measured (unknown).
    static func room(_ span: CGFloat?) -> CGFloat? { span.map { max(0, $0 - IslandConstants.occupancyMargin) } }

    /// The one width rule for every shape beside the notch (compact wings, the bezel bar, hover):
    /// `min(desired, leftLimit, rightLimit)`, one value used for BOTH sides, so the two sides can
    /// never differ. A nil limit is an unknown side: it does not clamp (the default width), only a
    /// known measurement does. Never under `floor`; whole points.
    static func symmetricSide(desired: CGFloat, leftLimit: CGFloat?, rightLimit: CGFloat?, floor: CGFloat = 0) -> CGFloat {
        var side = desired
        if let leftLimit { side = min(side, leftLimit) }
        if let rightLimit { side = min(side, rightLimit) }
        return max(floor, side).rounded(.down)
    }

    /// A live activity's wing on a shown menu bar: what the face needs, kept within this range.
    static let liveWingRange: ClosedRange<CGFloat> = 70...90
    /// The narrowest a live activity's wing gets when the menus reach toward the notch: the icon alone.
    static let liveWingMinimum: CGFloat = 36

    /// A live activity on a shown menu bar (round 4, the user's correction): always two equal wings
    /// along the bezel, merged with the notch, never closed or under it. `menuSpan` (nil without
    /// Accessibility: the default width) is the free span left of the notch up to the frontmost
    /// app's last menu title (0 when the menus run past the notch); it only shrinks both wings
    /// equally, down to `liveWingMinimum`. Status items and privacy indicators are never covered
    /// (design spec 6): `statusLeft` and `statusRight` (the never-cover spans, nil: nothing to keep
    /// clear) cap both wings, and with under `liveWingMinimum` left the Island stays the notch,
    /// its content on click. Full screen, an auto-hidden bar, urgent notices and idle faces keep
    /// `collapsedMode`.
    static func liveWings(_ content: IslandWingContent, menuSpan: CGFloat?, statusLeft: CGFloat? = nil,
                          statusRight: CGFloat? = nil) -> IslandMode {
        let ear = IslandConstants.peekTopRadius
        let strip = content.bar ? IslandConstants.barStrip : 0
        let full = wing(max(content.left, content.trailingWidth(compact: false)))
        let compact = wing(max(content.left, content.trailingWidth(compact: true)))
        let needed = full <= liveWingRange.upperBound ? full : compact
        let wanted = min(max(needed, liveWingRange.lowerBound), liveWingRange.upperBound)
        // The hard cap: what must never be covered, less the ear, the same on both sides.
        let hard = [room(statusLeft), room(statusRight)].compactMap { $0 }.min().map { ($0 - ear).rounded(.down) }
        if let hard, hard < liveWingMinimum { return .closed }
        var width = symmetricSide(desired: wanted, leftLimit: room(menuSpan).map { $0 - ear }, rightLimit: nil,
                                  floor: liveWingMinimum)
        if let hard { width = min(width, hard) }
        if content.right > 0, full <= width {
            return .wings(IslandWings(left: width, right: width, strip: strip, layout: .split))
        }
        if content.right > 0, compact <= width {
            return .wings(IslandWings(left: width, right: width, strip: strip, layout: .split, compact: true))
        }
        // The icon alone in the left wing and an equal, empty right wing: smaller only if it must be.
        let pad = IslandConstants.minimumTightPadding
        let small = content.left + 2 * pad > width
        let glyph = small ? content.smallLeft : content.left
        let padding = min(IslandConstants.wingPadding, max(pad, ((width - glyph) / 2).rounded(.down)))
        return .wings(IslandWings(left: width, right: width, strip: strip, layout: .symbol(onLeft: true),
                                  glyphSize: small ? IslandConstants.tightGlyphSize : IslandConstants.wingFontSize,
                                  padding: padding))
    }

    /// The bezel-expanded bar (the details along the bezel): both sides equal, as far as the
    /// default reach (`bezelDefaultSide`; up to `bezelMaximumSide` once the menus are measured),
    /// clamped by the free span left of the notch up to the frontmost app's last menu title
    /// (`menuSpan`, Accessibility; nil: not known) and by the free span right of it up to the first
    /// status item (`statusSpan`; nil: not known), never under `liveWingMinimum`, and never past
    /// either edge of the display. Height: the notch's plus `bezelExtraHeight`.
    static func bezel(notch: CGRect, frame: CGRect, menuSpan: CGFloat?, statusSpan: CGFloat?,
                      statusLeft: CGFloat? = nil) -> IslandBezel {
        let desired = menuSpan == nil ? IslandConstants.bezelDefaultSide : IslandConstants.bezelMaximumSide
        let left = [room(menuSpan), room(statusLeft)].compactMap { $0 }.min()
        var side = symmetricSide(desired: desired, leftLimit: left, rightLimit: room(statusSpan),
                                 floor: liveWingMinimum)
        side = max(0, min(side, notch.minX - frame.minX, frame.maxX - notch.maxX).rounded(.down))
        return IslandBezel(side: side, height: notch.height + IslandConstants.bezelExtraHeight)
    }

    /// The measured rules, for idle faces, urgent items, full screen and an auto-hidden bar (a live
    /// activity on a shown bar takes `liveWings`).
    /// `allowsBelow`: the strip under the notch is for what must be seen now (an urgent item, a
    /// timer); anything else with no room on either side stays the closed notch (it is in the
    /// expanded Island), so a charging, music or keep-awake face never hangs over app content.
    static func collapsedMode(_ content: IslandWingContent, leftSpan: CGFloat?, rightSpan: CGFloat?,
                              idle: Bool = false, allowsBelow: Bool = true) -> IslandMode {
        let ear = IslandConstants.peekTopRadius
        // One room for both sides (the one width rule): an unknown side does not limit it, a
        // measured one does; a candidate fits only when its one width and the ear fit that room.
        let room = symmetricSide(desired: .greatestFiniteMagnitude, leftLimit: room(leftSpan), rightLimit: room(rightSpan))
        let strip = content.bar ? IslandConstants.barStrip : 0
        var candidates: [IslandWings] = []
        if content.right > 0 {
            // The glyph left of the notch, the live element right of it, both wings the wider
            // piece's width (the shorter side padded).
            for compact in [false, true] {
                let equal = wing(max(content.left, content.trailingWidth(compact: compact)))
                candidates.append(IslandWings(left: equal, right: equal, strip: strip, layout: .split, compact: compact))
            }
        }
        if !idle {
            // The icon alone, still symmetric: the glyph in the left wing and an equal, empty right wing.
            candidates.append(IslandWings(left: wing(content.left), right: wing(content.left), strip: strip,
                                          layout: .symbol(onLeft: true)))
            // Last before the closed notch: the same pair, tighter: the symbol at the wing size,
            // then smaller, never with less than `minimumTightPadding` between the glyph and the
            // ear's curve (a battery's nub touched it at 1 to 2 pt).
            for (width, size) in [(content.left, IslandConstants.wingFontSize),
                                  (content.smallLeft, IslandConstants.tightGlyphSize)] {
                for pad in IslandConstants.tightWingPaddings where pad >= IslandConstants.minimumTightPadding {
                    let side = (width + 2 * pad).rounded(.up)
                    candidates.append(IslandWings(left: side, right: side, strip: strip, layout: .symbol(onLeft: true),
                                                  glyphSize: size, padding: pad))
                }
            }
        }
        for candidate in candidates where candidate.side <= IslandConstants.maximumWing && candidate.side + ear <= room {
            return .wings(candidate)
        }
        if idle || !allowsBelow { return .closed }
        return .below(ear: min(ear, room).rounded(.down))
    }
}
