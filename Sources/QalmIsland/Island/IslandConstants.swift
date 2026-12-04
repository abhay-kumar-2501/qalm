import CoreGraphics
import Foundation

/// Behaviour and geometry constants of the Island. The Island draws its own small visual language
/// (pure black, SF Pro, SF Symbols, white text) locally, so it does not depend on the HUD tokens.
enum IslandConstants {
    // MARK: Shape radii (top = the concave ears flaring into the menu bar, bottom = convex)

    static let closedTopRadius: CGFloat = 6
    static let closedBottomRadius: CGFloat = 10
    static let peekTopRadius: CGFloat = 7
    static let peekBottomRadius: CGFloat = 12
    static let openTopRadius: CGFloat = 12
    static let openBottomRadius: CGFloat = 22

    // MARK: Collapsed sizes

    /// Inner padding of one wing (each side of its content).
    static let wingPadding: CGFloat = 6
    /// A wing narrower than this is not drawn (the content moves under the notch instead).
    static let minimumWing: CGFloat = 24
    /// Widest a wing may grow.
    static let maximumWing: CGFloat = 100
    /// The thin level-bar strip under the notch row of a volume or brightness readout.
    static let barStrip: CGFloat = 6
    /// The strip under the notch when the wings have no room.
    static let belowStrip: CGFloat = 22
    /// Kept clear between a wing and the nearest menu title or status item.
    static let occupancyMargin: CGFloat = 8
    /// A free span that cannot be read counts as this wide.
    static let unknownSpan: CGFloat = 44
    /// The smallest text the Island draws.
    static let minimumFontSize: CGFloat = 11
    /// Width of the battery glyph (body and terminal nub) in a wing.
    static let batteryGlyphWidth: CGFloat = 26
    /// Text size of the collapsed readouts.
    static let wingFontSize: CGFloat = 12
    /// Width reserved for an SF Symbol in a wing.
    static let symbolWidth: CGFloat = 16

    // MARK: Expanded

    /// Wanted expanded width; the real one keeps the panel centred on whole points.
    static let expandedWidth: CGFloat = 420
    static let expandedMinHeight: CGFloat = 130
    static let expandedMaxHeight: CGFloat = 170
    static let expandedPadding: CGFloat = 14
    static let expandedHeaderHeight: CGFloat = 34
    static let expandedSubtitleHeight: CGFloat = 15
    static let expandedBarHeight: CGFloat = 10
    static let expandedActionsHeight: CGFloat = 26
    static let expandedGap: CGFloat = 6
    /// A notice's message wraps to at most this many lines in the expanded Island.
    static let maxMessageLines = 3
    /// Text size of a subtitle or notice message in the expanded Island.
    static let messageFontSize: CGFloat = 12
    /// Most actions offered in the expanded Island.
    static let maxActions = 3
    /// Room under the expanded shape for its shadow (inside the panel).
    static let shadowMargin: CGFloat = 14
    static let shadowRadius: CGFloat = 8
    static let shadowOpacity: Double = 0.35

    // MARK: No-notch pill

    static let pillHeight: CGFloat = 28
    static let pillGap: CGFloat = 6
    static let pillWidth: CGFloat = 220
    static let pillExpandedWidth: CGFloat = 380
    /// Menu bar band height assumed where the screen reports none (auto-hidden bar, no notch).
    static let fallbackBandHeight: CGFloat = 24
    /// The Accessibility read of the frontmost app's menu bar gives up after this long.
    static let accessibilityTimeout: Float = 0.15

    // MARK: Pointer

    /// Hover intent before the Island opens.
    static let hoverDwell: Double = 0.1
    /// The Island starts closing this soon after the pointer leaves its shape: a tiny grace so a
    /// pointer grazing the edge does not flicker it, otherwise real time.
    static let collapseDelay: Double = 0.07
    static let pinTimeout: Double = 20

    // MARK: Motion

    /// Open: spring(response 0.38, damping 0.78). Close: spring(0.28, 0.9). Peek: spring(0.28, 0.85).
    static let openResponse: Double = 0.38
    static let openDamping: Double = 0.78
    static let closeResponse: Double = 0.28
    static let closeDamping: Double = 0.9
    static let peekResponse: Double = 0.28
    static let peekDamping: Double = 0.85
    /// Content fades in this long after the shape starts, from an 8 pt blur.
    static let contentDelay: Double = 0.12
    static let contentBlur: CGFloat = 8
    /// Content fades out this fast, before the shape closes.
    static let contentFadeOut: Double = 0.08
    /// Reduce Motion: a plain cross-fade of this length.
    static let crossFade: Double = 0.2
    /// The panel shrinks to the new shape this long after a shrinking morph starts (the spring has settled).
    static let shrinkSettle: Double = 0.5

    // MARK: Arbitration (6.4)

    static let minimumDwell: Double = 0.8
    static let queueCapacity = 3
    static let queueMaxAge: Double = 5
    static let rateLimitWindow: Double = 2
    static let noticeTransientSeconds: Double = 8
    static let maxBadges = 2
    static let maxTrayRows = 3

    // MARK: System sources (6.4 table)

    static let plugSeconds: Double = 4
    static let lowPowerSeconds: Double = 3
    static let criticalSeconds: Double = 8
    /// Volume and brightness readouts stay this long after the last change.
    static let volumeSeconds: Double = 1.5
    static let brightnessSeconds: Double = 1.5
    static let micMuteSeconds: Double = 1.5
    static let routeSeconds: Double = 3
    static let privacyStartSeconds: Double = 3
    static let bluetoothSeconds: Double = 4
    static let alertSeconds: Double = 8
    /// `battery.percent` thresholds that raise `power.critical` on battery.
    static let criticalThresholds: [Double] = [10, 5]

    // MARK: Quick actions

    /// The "timer" quick action starts this many seconds (when `time.startTimer` exists).
    static let quickTimerSeconds: Double = 300
}
