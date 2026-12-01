import CoreGraphics
import Foundation

/// Behaviour constants of the Island (spec section 6): geometry the spec fixes and the
/// arbitration and pointer timings. Visual values (colours, fonts, animations, radii) are never
/// here; they come from `HUDTheme.current` through the HUD tokens.
enum IslandConstants {
    // MARK: Geometry (6.1 to 6.3)

    /// The Peek tab under the notch is the notch's width (179 pt here) and this tall.
    static let peekHeight: CGFloat = 22
    /// Expanded tray width (440 with Now Playing, which is cut from v2.0).
    static let trayWidth: CGFloat = 380
    static let trayMinHeight: CGFloat = 96
    static let trayMaxHeight: CGFloat = 188
    /// The no-notch pill: height, gap below the menu bar band, width.
    static let pillHeight: CGFloat = 28
    static let pillGap: CGFloat = 6
    static let pillWidth: CGFloat = 200
    /// Fillets joining the notch to the tray.
    static let fillet: CGFloat = 8
    /// Menu bar band height assumed where the screen reports none (auto-hidden bar, no notch).
    static let fallbackBandHeight: CGFloat = 24

    // MARK: Wings and occupancy (6.2)

    /// A wing narrower than this is not drawn.
    static let minimumWing: CGFloat = 24
    /// Wanted wing width while idle.
    static let idleWingWanted: CGFloat = 40
    /// Widest a wing may grow for an activity.
    static let activityWingWantedMax: CGFloat = 120
    /// Kept clear between a wing and the nearest menu title or status item.
    static let occupancyMargin: CGFloat = 8
    /// A free span that cannot be read counts as this wide.
    static let unknownSpan: CGFloat = 44
    /// Badge dot diameter and the most badges shown.
    static let badgeDiameter: CGFloat = 5
    static let maxBadges = 2
    /// Most other-ongoing rows in the tray (6.4 rule 10).
    static let maxTrayRows = 3
    /// The Accessibility read of the frontmost app's menu bar gives up after this long.
    static let accessibilityTimeout: Float = 0.15

    // MARK: Pointer (6.2)

    static let hoverDwell: Double = 0.15
    static let collapseDelay: Double = 0.4
    static let pinTimeout: Double = 20

    // MARK: Arbitration (6.4)

    /// A transient stays at least this long before a higher-ranked transient replaces it.
    static let minimumDwell: Double = 0.8
    static let queueCapacity = 3
    /// A queued transient older than this is dropped rather than shown late.
    static let queueMaxAge: Double = 5
    /// `clipboard.captured` and `windows.snapped`: at most one per this many seconds.
    static let rateLimitWindow: Double = 2
    /// How long a notice shows as a transient before it becomes a badge.
    static let noticeTransientSeconds: Double = 8
    /// An `ended` event this close to a transient's natural expiry is the bus's own clock, which
    /// the arbiter overrides with its own.
    static let naturalExpiryTolerance: Double = 0.05

    // MARK: System sources (6.4 table)

    static let plugSeconds: Double = 4
    static let criticalSeconds: Double = 8
    static let volumeSeconds: Double = 1.6
    static let routeSeconds: Double = 3
    static let privacyStartSeconds: Double = 3
    static let bluetoothSeconds: Double = 4
    static let alertSeconds: Double = 8
    /// `battery.percent` thresholds that raise `power.critical` on battery.
    static let criticalThresholds: [Double] = [10, 5]
    /// Longest device name in a collapsed readout.
    static let routeNameCharacters = 8

    // MARK: Glyphs

    static let coreBarCount = 10
    static let coreBarHeight: CGFloat = 10
    static let batteryRingSize: CGFloat = 12
    static let glyphSize: CGFloat = 14

    // MARK: Quick actions

    /// The "timer" quick action starts this many seconds (when `time.startTimer` exists).
    static let quickTimerSeconds: Double = 300
}
