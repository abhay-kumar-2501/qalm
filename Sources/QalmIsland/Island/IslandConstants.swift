import CoreGraphics
import Foundation

/// Behavior and geometry constants of the Island. The Island draws its own small visual language
/// (pure black, SF Pro, SF Symbols, white text) locally, so it does not depend on the HUD tokens.
enum IslandConstants {
    // MARK: Shape radii (top = the concave ears flaring into the menu bar, bottom = convex)

    /// The hardware notch's bottom radius over its height (`NotchMetrics.bottomRadius`): 10 pt at
    /// the default 32 pt. Closed, wings, strip and bar take their bottom radius from it.
    static let notchRadiusRatio: CGFloat = 10.0 / 32.0
    static let peekTopRadius: CGFloat = 7
    static let openTopRadius: CGFloat = 12
    static let openBottomRadius: CGFloat = 22

    // MARK: Collapsed sizes

    /// Inner padding of one wing (each side of its content).
    static let wingPadding: CGFloat = 6
    /// The last wing before the closed notch: the symbol alone with the most of these paddings that fits, at the
    /// wing size and then at `tightGlyphSize` (round 3: with qalm's readout beside the notch and
    /// no Accessibility, the right side has about 43 pt, which a normal symbol wing does not fit).
    static let tightWingPaddings: [CGFloat] = [3, 2, 1]
    /// The least room between a tight wing's glyph and the ear's curve.
    static let minimumTightPadding: CGFloat = 3
    static let tightGlyphSize: CGFloat = 10
    /// A wing narrower than this is not drawn (the content moves under the notch instead).
    static let minimumWing: CGFloat = 24
    /// Widest a wing may grow.
    static let maximumWing: CGFloat = 100
    /// The thin level-bar strip under the notch row (no face asks for it since the levels moved
    /// their bar into the right wing; kept for the planner's `bar` seam).
    static let barStrip: CGFloat = 6
    /// The volume or brightness bar under its value in the right wing, and the gap above it.
    static let wingLevelBarHeight: CGFloat = 3
    /// The fixed slot before a level's value for its press mark, and the gap after it.
    static let levelMarkSlot: CGFloat = 9
    static let levelMarkGap: CGFloat = 2
    static let wingLevelBarGap: CGFloat = 2
    /// The strip under the notch when the wings have no room.
    static let belowStrip: CGFloat = 22
    /// Kept clear between a wing and the nearest menu title or status item.
    static let occupancyMargin: CGFloat = 12
    /// Kept clear between the Island and a macOS privacy indicator (spec 6: a few points; the
    /// expand spring overshoots under 1.3 pt).
    static let indicatorClearance: CGFloat = 4
    /// Room left for a privacy indicator macOS is about to show (a mic or camera just started and
    /// the window list does not have it yet): about one pill-shaped status item.
    static let indicatorReserve: CGFloat = 44
    /// Re-reads of the window list after a mic, camera or call starts or ends, while macOS fades
    /// its indicator in or out (one-shots, never a poll).
    static let indicatorSettleReads: [Double] = [0.25, 0.75]
    /// A shape change within this long of the last window-list read uses that read.
    static let spansReadInterval: Double = 0.1
    /// The pointer entering the Island re-reads the window list at most this often (hover).
    static let openReadInterval: Double = 0.5
    /// Gap between the symbol and the value when both share one wing.
    static let symbolGap: CGFloat = 5
    /// Longest text a wing shows (round 2 E#9): longer values are cut at the source, a multi-field
    /// readout keeps its first fields.
    static let maxWingCharacters = 8
    /// The smallest text the Island draws.
    static let minimumFontSize: CGFloat = 11
    /// Text size of the collapsed readouts (13 pt medium, like the menu bar; round 2 E#14).
    static let wingFontSize: CGFloat = 13

    // MARK: Expanded

    /// Wanted expanded width; the real one keeps the panel centered on whole points.
    static let expandedWidth: CGFloat = 420
    static let expandedMinHeight: CGFloat = 130
    /// Room for the primary, its actions and three tray rows (B8).
    static let expandedMaxHeight: CGFloat = 240
    /// Side and bottom inset of the expanded content.
    static let expandedPadding: CGFloat = 14
    /// Space between the bottom of the menu bar band and the first row (V4: the same for every face).
    static let expandedTopPadding: CGFloat = 8
    /// The symbol's circle in the expanded header, and the gap after it (tray rows align with it).
    static let expandedSymbolFrame: CGFloat = 32
    static let expandedSymbolSpacing: CGFloat = 10
    static let expandedBarHeight: CGFloat = 10
    static let expandedActionsHeight: CGFloat = 28
    static let expandedGap: CGFloat = 6
    /// One row of another running activity under the primary (B8).
    static let trayRowHeight: CGFloat = 24
    /// A notice's message wraps to at most this many lines in the expanded Island.
    static let maxMessageLines = 3
    /// Text size of a subtitle or notice message in the expanded Island.
    static let messageFontSize: CGFloat = 12
    /// Most actions offered in the expanded Island.
    static let maxActions = 3

    // MARK: Bezel-expanded (the details along the top edge)

    /// Each side's reach past the notch when nothing beside it limits it.
    static let bezelMaximumSide: CGFloat = 200
    /// How much taller than the notch the bar is (at most 8 pt, so it stays a bezel, not a card).
    static let bezelExtraHeight: CGFloat = 6
    /// Inset of the bar's content from its outer edges (past the bottom corner's curve).
    static let bezelPadding: CGFloat = 12
    /// An event (plug, unplug, music starting, a call, a timer done, a notice) shows its details
    /// along the bezel this long, then the bar settles back into the compact wings.
    static let bezelSeconds: Double = 3
    /// However many events arrive, one run of the bar lasts at most this long from its first event.
    static let bezelMaximumRun: Double = 6
    /// The same kind of event (the charger, music, the mic or camera, a timer, a notice) plays the
    /// bar at most once in this long; the wings still show every change.
    static let bezelKindInterval: Double = 30
    /// An event plays the bar only when each side would reach at least this far (a crowded menu
    /// bar keeps the wings; a click still shows the bar).
    static let bezelAutoMinimumSide: CGFloat = 80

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

    /// Hover intent before the Island opens: long enough that a pointer passing over the wings on
    /// its way to a menu or status icon does not open it (B6).
    static let hoverDwell: Double = 0.18
    /// The Island starts closing this long after the pointer leaves its shape, so a pointer
    /// grazing the edge does not make it twitch (B11).
    static let collapseDelay: Double = 0.3
    /// A clicked-open Island closes this long after the pointer leaves it (B10).
    static let pinTimeout: Double = 3
    /// A menu tracking begin with no end this long after it stops holding hover off (a missed end
    /// notification); a one-shot, cancelled by the end.
    static let menuTrackingTimeout: Double = 30
    /// After a Space change the window list is read once more this much later (full-screen
    /// transitions animate); a one-shot, cancelled by the next event.
    static let spaceSettle: Double = 0.5
    /// Status item moves and resizes (the readout's width changes on ticks) are re-measured once,
    /// this long after the last one: a trailing one-shot, cancelled on suspend and stop.
    static let statusItemsSettle: Double = 0.15
    /// While the Island shows a shape the menu bar's spans size (wings, the bar, the card), the
    /// window list is read again (off the main thread) when no read has happened for this long, so
    /// an indicator that comes without any event qalm sees (screen recording, location) is given
    /// way to (C1). Everything with an event (an app, a Space, a mic or camera, a status item
    /// moving) is read on that event. Never while closed.
    static let liveRecheckInterval: Double = 2

    // MARK: Motion

    /// How much the closed Island's content grows under the pointer (the click affordance).
    static let hoverContentScale: CGFloat = 1.03
    // The springs, fades and content swap live in `IslandMotion` (one source for every transition).
    /// The panel shrinks to the new shape this long after a shrinking morph starts (the spring has settled).
    static let shrinkSettle: Double = IslandMotion.settleSeconds

    // MARK: Arbitration (6.4)

    static let minimumDwell: Double = 0.8
    static let queueCapacity = 3
    static let queueMaxAge: Double = 5
    static let rateLimitWindow: Double = 2
    static let noticeTransientSeconds: Double = 8
    static let maxBadges = 2
    static let maxTrayRows = 3

    // MARK: System sources (6.4 table)

    /// The charger connect or disconnect transient: the charge sweep (or the unplug fade) plays,
    /// then the Island settles into what is primary (the compact charging wings, or nothing).
    static let plugSeconds: Double = 2.5
    /// A plug change must hold this long before it is announced: a fast plug-unplug shows once,
    /// for the state it settled in, or not at all when it ended where it started.
    static let plugDebounce: Double = 0.3
    /// The disconnect transient: shorter and quieter than the connect one (`IslandChargeSequence`).
    static let unplugSeconds: Double = 1.6
    static let lowPowerSeconds: Double = 3
    static let criticalSeconds: Double = 8
    /// "Fully charged": shown once when the battery reaches 100 % on the charger.
    static let fullSeconds: Double = 3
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
