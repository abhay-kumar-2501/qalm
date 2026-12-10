import SwiftUI

/// The Island's one motion language: every transition (the shape expanding, contracting and
/// morphing between forms, content swapping, level bars and counters moving) uses these values and
/// nothing else, so a later per-activity animation plugs in by reusing them.
///
/// The shape moves on one pair of springs (`IslandSpring`, played by Core Animation from
/// `IslandMorphTimeline`): `expand` when it grows (a slight, bounded bounce), `contract` when it
/// shrinks (critically damped: no overshoot). Content is laid out at its final place from the first
/// frame and revealed by the growing shape's mask, so it emerges from the notch; it fades in once
/// the shape is half open. Reduce Motion: a plain cross-fade, nothing scales, springs or counts.
enum IslandMotion {
    /// The shape growing: 0.40 s, bounce 0.15 (peak overshoot 0.63%).
    nonisolated static let expand = IslandSpring(duration: 0.40, bounce: 0.15)
    /// The shape shrinking, and values moving in place: 0.32 s, no bounce.
    nonisolated static let contract = IslandSpring(duration: 0.32, bounce: 0)
    /// Content scales from this to 1 as it fades in.
    nonisolated static let contentScale: CGFloat = 0.96
    /// How far the critically damped `contract` spring has gone at `t` seconds, from rest (0...1).
    nonisolated static func progress(at t: Double) -> Double { min(1, max(0, contract.progress(at: t))) }

    /// Content fades in once the growing shape is half open (from the spring itself); it fades out
    /// this fast, inside the shrinking shape's mask.
    nonisolated static let contentDelay: Double = expand.time(toReach: 0.5)
    nonisolated static let contentFadeIn: Double = 0.18
    nonisolated static let contentFadeOut: Double = 0.1
    /// Reduce Motion: a plain cross-fade of this length (the shape too).
    nonisolated static let crossFade: Double = 0.2

    /// The SwiftUI twin of `contract`, for what moves in place inside the content.
    static var spring: Animation { .spring(duration: contract.duration, bounce: contract.bounce) }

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

/// Fades content in from `scale` (0.96 to 1; 1 under Reduce Motion), growing from the top center: the notch.
struct IslandSwapFade: ViewModifier {
    let hidden: Bool
    let scale: CGFloat
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).scaleEffect(hidden ? scale : 1, anchor: .top)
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
    nonisolated static let revealStart: Double = IslandMotion.contentDelay
    nonisolated static let countUpSeconds: Double = 0.7
    /// The percentage counts up from this far below the charge (a short, readable count).
    nonisolated static let countUpSpan: Double = 20
    nonisolated static let shimmerSeconds: Double = 0.9
    nonisolated static let boltFromScale: CGFloat = 0.6
    nonisolated static let unplugFadeSeconds: Double = 0.4

    /// The whole transient: connect holds about 2.5 s, disconnect is shorter.
    var total: Double { connect ? IslandConstants.plugSeconds : IslandConstants.unplugSeconds }
    /// The contraction into the compact wings starts here (the shared spring takes the rest).
    var settleStart: Double { total - IslandMotion.contract.duration }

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
        let x = boltProgress(at: t)
        return connect ? x : 1 - x
    }

    /// The bolt's scale at `t`: from `boltFromScale` to 1 on connect (on the shared spring's curve).
    func boltScale(at t: Double) -> CGFloat {
        guard connect, !reduceMotion else { return 1 }
        return Self.boltFromScale + (1 - Self.boltFromScale) * CGFloat(boltProgress(at: t))
    }

    private func boltProgress(at t: Double) -> Double {
        let elapsed = max(0, t - Self.revealStart)
        return connect ? IslandMotion.progress(at: elapsed) : min(elapsed / Self.unplugFadeSeconds, 1)
    }

    /// The reveal has finished (nothing left to draw per frame).
    func revealDone(at t: Double) -> Bool { reduceMotion || t >= Self.revealStart + Self.revealSeconds }
    nonisolated static let revealSeconds: Double = max(countUpSeconds, IslandMotion.contract.time(toReach: 0.995),
                                                       unplugFadeSeconds)
}

// MARK: - Marquee

/// One line of text that scrolls only when it does not fit: it waits, glides to show its end, waits
/// and glides back, for as long as it is on screen (the view going away stops it). It starts from
/// the text's beginning, the right end for right-to-left text. Reduce Motion: no scrolling, the
/// text truncates with an ellipsis.
struct IslandMarqueeText: View {
    let text: String
    let font: NSFont
    var color: Color = IslandStyle.primary
    @Environment(\.hudRendering) private var rendering
    @Environment(\.layoutDirection) private var layoutDirection

    /// The wait at each end, and the glide's speed.
    nonisolated static let pauseSeconds: Double = 1.5
    nonisolated static let pointsPerSecond: Double = 30

    /// How far the text must move to show its end; 0 when it fits (no marquee). Pure.
    nonisolated static func overflow(textWidth: CGFloat, available: CGFloat) -> CGFloat {
        available > 0 ? max(0, ceil(textWidth - available)) : 0
    }

    /// Whether the marquee scrolls at all. Pure.
    nonisolated static func scrolls(overflow: CGFloat, reduceMotion: Bool) -> Bool { overflow > 0 && !reduceMotion }

    /// The text's horizontal offset in its frame: from its beginning to its end. The beginning is
    /// the frame's leading edge when the text runs the layout's way, else the far end (SwiftUI
    /// mirrors offsets in a right-to-left layout, so only the mismatch matters). Pure.
    nonisolated static func offset(overflow: CGFloat, rightToLeft: Bool, layoutRightToLeft: Bool = false,
                                   scrolled: Bool) -> CGFloat {
        let againstLayout = rightToLeft != layoutRightToLeft
        return againstLayout ? (scrolled ? 0 : -overflow) : (scrolled ? -overflow : 0)
    }

    /// Where the text sits when it fits or truncates: its beginning at the frame's leading edge
    /// when it runs the layout's way, else at the trailing edge. Pure.
    nonisolated static func restingAlignment(rightToLeft: Bool, layoutRightToLeft: Bool) -> Alignment {
        rightToLeft != layoutRightToLeft ? .trailing : .leading
    }

    /// Whether the text's first strong character runs right to left (Arabic, Hebrew), from Core
    /// Text's layout of it. Pure.
    nonisolated static func isRightToLeft(_ text: String) -> Bool {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text))
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return false }
        let first = runs.min { CTRunGetStringRange($0).location < CTRunGetStringRange($1).location }
        return first.map { CTRunGetStatus($0).contains(.rightToLeft) } ?? false
    }

    var body: some View {
        GeometryReader { geometry in
            // A new title is a new line with its own scroll state: it starts at its beginning,
            // never mid-glide from the old one.
            IslandMarqueeLine(text: text, font: font, color: color, available: geometry.size.width,
                              reduceMotion: rendering.accessibility.reduceMotion,
                              layoutRightToLeft: layoutDirection == .rightToLeft)
                .id(text)
        }
        .frame(height: IslandText.lineHeight(font))
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}

/// One title in `IslandMarqueeText`, at the width it has.
private struct IslandMarqueeLine: View {
    let text: String
    let font: NSFont
    let color: Color
    let available: CGFloat
    let reduceMotion: Bool
    let layoutRightToLeft: Bool
    @State private var scrolled = false

    var body: some View {
        let textWidth = ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
        let rightToLeft = IslandMarqueeText.isRightToLeft(text)
        let overflow = IslandMarqueeText.overflow(textWidth: textWidth, available: available)
        if IslandMarqueeText.scrolls(overflow: overflow, reduceMotion: reduceMotion) {
            label
                .fixedSize()
                .offset(x: IslandMarqueeText.offset(overflow: overflow, rightToLeft: rightToLeft,
                                                    layoutRightToLeft: layoutRightToLeft, scrolled: scrolled))
                .animation(.easeInOut(duration: max(1, Double(overflow) / IslandMarqueeText.pointsPerSecond))
                    .delay(IslandMarqueeText.pauseSeconds).repeatForever(autoreverses: true), value: scrolled)
                .frame(width: available, alignment: .leading)
                .clipped()
                .onAppear { scrolled = true }
        } else {
            label
                .truncationMode(.tail)
                .frame(width: available, alignment: IslandMarqueeText.restingAlignment(
                    rightToLeft: rightToLeft, layoutRightToLeft: layoutRightToLeft))
        }
    }

    private var label: some View {
        Text(text)
            .font(Font(font as CTFont))
            .foregroundStyle(color)
            .lineLimit(1)
    }
}
