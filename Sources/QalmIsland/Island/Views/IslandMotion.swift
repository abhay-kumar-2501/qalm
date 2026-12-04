import SwiftUI

/// The Island's one motion language: every transition (the shape expanding, contracting and
/// morphing between wing sizes, content swapping, level bars and counters moving) uses these
/// values and nothing else, so a later per-activity animation plugs in by reusing them.
///
/// The shape moves on a critically damped spring (damping fraction 1: no overshoot, no bounce,
/// settles in about `response`). Content swaps cross-fade with a slight scale (0.96 to 1) and are
/// laid out at their final width from the first frame, so text never truncates while the shape
/// moves. Reduce Motion: a plain cross-fade, nothing scales, springs or counts.
enum IslandMotion {
    /// The spring's response (about how long it takes to settle), in seconds.
    nonisolated static let response: Double = 0.45
    /// Critically damped: 1 means no overshoot. Never below 1.
    nonisolated static let dampingFraction: Double = 1
    /// Content scales from this to 1 as it fades in.
    nonisolated static let contentScale: CGFloat = 0.96
    /// Content fades in this long after the shape starts moving, and out this fast before it closes.
    nonisolated static let contentDelay: Double = 0.08
    nonisolated static let contentFadeIn: Double = 0.26
    nonisolated static let contentFadeOut: Double = 0.1
    /// Reduce Motion: a plain cross-fade of this length.
    nonisolated static let crossFade: Double = 0.2

    /// The shared spring.
    static var spring: Animation { .spring(response: response, dampingFraction: dampingFraction) }

    /// The motion for a change of the Island's shape (expand, contract, a wing resize): the
    /// shared spring; a contraction waits for the content to fade first. Reduce Motion: a cross-fade.
    static func shape(from old: IslandMode, to new: IslandMode, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeInOut(duration: crossFade) }
        if !new.isExpanded, old.isExpanded || (new.isClosed && !old.isClosed) {
            return spring.delay(contentFadeOut / 2)
        }
        return spring
    }

    /// A value that moves in place (a level bar, a battery fill, a counter): the shared spring,
    /// or none under Reduce Motion (it lands at once).
    static func value(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : spring }

    /// What a content swap plays, as plain values (tests check the Reduce Motion path).
    struct Swap: Sendable, Equatable {
        var scale: CGFloat
        var delay: Double
        var duration: Double
    }

    static func swap(reduceMotion: Bool) -> Swap {
        reduceMotion ? Swap(scale: 1, delay: 0, duration: crossFade)
            : Swap(scale: contentScale, delay: contentDelay, duration: contentFadeIn)
    }
}

/// Fades content in from `scale` (0.96 to 1; 1 under Reduce Motion).
struct IslandSwapFade: ViewModifier {
    let hidden: Bool
    let scale: CGFloat
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).scaleEffect(hidden ? scale : 1)
    }
}

extension AnyTransition {
    /// The shared content swap: a cross-fade with a slight scale in, a quick fade out.
    static func islandContent(reduceMotion: Bool) -> AnyTransition {
        let swap = IslandMotion.swap(reduceMotion: reduceMotion)
        if reduceMotion { return .opacity.animation(.easeInOut(duration: swap.duration)) }
        return .asymmetric(
            insertion: .modifier(active: IslandSwapFade(hidden: true, scale: swap.scale),
                                 identity: IslandSwapFade(hidden: false, scale: swap.scale))
                .animation(.easeOut(duration: swap.duration).delay(swap.delay)),
            removal: .opacity.animation(.easeIn(duration: IslandMotion.contentFadeOut)))
    }
}

/// A whole number that counts to its value as it animates (the charging percentage counting up,
/// a level readout moving), drawn at the width of its widest form so nothing shifts. Only
/// redrawn while an animation runs; still otherwise.
struct IslandCountingText: View, @MainActor Animatable {
    var value: Double
    var suffix = "%"
    var font: Font

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text("\(Int(value.rounded()))\(suffix)")
            .font(font)
            .monospacedDigit()
    }
}

// MARK: - Charging sequence

/// The charger transient as a timeline (pure, so it is tested on a fake clock). Connect: the
/// Island widens on the shared spring, the bolt fades and scales in, the battery shimmers once
/// over its current fill, the percentage counts up to the charge, it holds, then contracts into
/// the compact charging wings. Disconnect is shorter and quieter: the bolt fades out, the battery
/// turns white, the time left shows only when macOS has an estimate. Reduce Motion: the final
/// state at once, cross-faded.
struct IslandChargeSequence: Sendable, Equatable {
    enum Phase: Sendable, Equatable { case widen, reveal, hold, settle, done }

    var connect: Bool
    /// The battery level, 0...100.
    var percent: Double
    var reduceMotion: Bool

    /// The bolt's fade and scale, and the count-up, start once the shape is mostly open.
    nonisolated static let revealStart: Double = IslandMotion.response * 0.6
    nonisolated static let countUpSeconds: Double = 0.7
    /// The percentage counts up from this far below the charge (a short, readable count).
    nonisolated static let countUpSpan: Double = 20
    nonisolated static let shimmerSeconds: Double = 0.9
    nonisolated static let boltFromScale: CGFloat = 0.6
    nonisolated static let unplugFadeSeconds: Double = 0.4

    /// The whole transient: connect holds about 2.5 s, disconnect is shorter.
    var total: Double { connect ? IslandConstants.plugSeconds : IslandConstants.unplugSeconds }
    /// The contraction into the compact wings starts here (the shared spring takes the rest).
    var settleStart: Double { total - IslandMotion.response }

    /// Where the count-up starts.
    var countFrom: Double { (connect && !reduceMotion) ? max(0, percent - Self.countUpSpan) : percent }

    func phase(at t: Double) -> Phase {
        if t >= total { return .done }
        if t >= settleStart { return .settle }
        if reduceMotion { return .hold }
        if t < Self.revealStart { return .widen }
        let revealEnd = Self.revealStart + (connect ? max(Self.countUpSeconds, Self.shimmerSeconds) : Self.unplugFadeSeconds)
        return t < revealEnd ? .reveal : .hold
    }

    /// The percentage shown at `t`: counts up (ease out) from `countFrom` to the charge, then holds it.
    func shownPercent(at t: Double) -> Double {
        guard connect, !reduceMotion else { return percent }
        let x = min(max((t - Self.revealStart) / Self.countUpSeconds, 0), 1)
        let eased = 1 - pow(1 - x, 3)
        return countFrom + (percent - countFrom) * eased
    }

    /// The bolt's opacity at `t`: fades in on connect, out on disconnect.
    func boltOpacity(at t: Double) -> Double {
        if reduceMotion { return connect ? 1 : 0 }
        let length = connect ? 0.3 : Self.unplugFadeSeconds
        let x = min(max((t - Self.revealStart) / length, 0), 1)
        return connect ? x : 1 - x
    }
}
