import SwiftUI

// Motion helpers and the few static marks (BRAND.md 10.5, spec 5.7). Every animation here is
// triggered by a cause, runs a bounded number of times and settles: nothing repeats forever.

public extension View {
    /// Glow is not part of the qalm look; kept so call sites compile. Draws nothing extra.
    func hudGlow(_ tint: HUDTint, active: Bool = true) -> some View { self }
}

/// Tick ruler along a section divider: a 3 pt tick every 8 pt, a 6 pt tick every 40 pt, `textTertiary`.
/// Static depth mark, meant for the focused card only; decorative, hidden from VoiceOver.
/// Height is 6 pt, width fills the proposal.
public struct HUDTickRuler: View {
    public static let minorLength: CGFloat = 3
    public static let majorLength: CGFloat = 6
    public static let minorSpacing: CGFloat = 8
    public static let majorSpacing: CGFloat = 40

    public init() {}

    /// Tick positions along the ruler for a given width: x and whether it is a long tick.
    public static func ticks(width: CGFloat) -> [(x: CGFloat, major: Bool)] {
        guard width > 0 else { return [] }
        let perMajor = Int(majorSpacing / minorSpacing)
        var result: [(x: CGFloat, major: Bool)] = []
        var index = 0
        while CGFloat(index) * minorSpacing <= width {
            result.append((CGFloat(index) * minorSpacing, index % perMajor == 0))
            index += 1
        }
        return result
    }

    public var body: some View {
        Canvas { context, size in
            var path = Path()
            for tick in Self.ticks(width: size.width) {
                path.move(to: CGPoint(x: tick.x, y: 0))
                path.addLine(to: CGPoint(x: tick.x, y: tick.major ? Self.majorLength : Self.minorLength))
            }
            context.stroke(path, with: .color(HUDColor.textTertiary),
                           style: StrokeStyle(lineWidth: HUDMetrics.hairline, lineCap: .round))
        }
        .frame(height: Self.majorLength)
        .accessibilityHidden(true)
    }
}

// MARK: - Surfacing

/// A panel or row surfacing (spec 5.7): opacity 0 to 1, scale 0.985 to 1 and blur 6 to 0 with
/// `appear`, rows settling up 4 pt with a 24 ms stagger. Under Reduce Motion: a plain 0.16 s fade.
/// Runs once on first appear.
public struct HUDBootSequence: ViewModifier {
    public static let rise: CGFloat = 4

    public let row: Int
    @Environment(\.hudRendering) private var rendering
    @State private var appeared = false

    public init(row: Int) { self.row = row }

    public func body(content: Content) -> some View {
        let a11y = rendering.accessibility
        let still = a11y.reduceMotion
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || still ? 0 : Self.rise)
            .scaleEffect(appeared || still ? 1 : HUDMotion.surfaceScale, anchor: .top)
            .blur(radius: appeared || still ? 0 : HUDMotion.surfaceBlur)
            .onAppear {
                guard !appeared else { return }
                let animation = HUDMotion.resolved(.appear, for: a11y)
                    .delay(HUDMotion.bootDelay(row: row, for: a11y))
                withAnimation(animation) { appeared = true }
            }
    }
}

public extension View {
    /// Surfaces this row on first appearance; `row` sets the stagger.
    func hudBoot(row: Int) -> some View { modifier(HUDBootSequence(row: row)) }
}

// MARK: - Ripple

/// One ring's animated values.
struct HUDRippleValues {
    var scale: CGFloat = 1
    var opacity: Double = 0
    var stroke: CGFloat = HUDMetrics.dataStroke
}

/// A ripple (BRAND.md 10.5): at most two rings, `rippleGap` apart, each growing from 1x to
/// `rippleScale`, fading from `rippleOpacity` to 0 and thinning from 1.5 to 0.5 pt, then gone.
/// Under Reduce Motion the ring fades in place for 0.16 s. Fires when `trigger` changes.
public struct HUDRippleModifier<Trigger: Equatable & Sendable>: ViewModifier {
    public var trigger: Trigger
    public var rings: Int
    public var radius: CGFloat
    public var tint: HUDTint
    @Environment(\.hudRendering) private var rendering

    public init(trigger: Trigger, rings: Int, radius: CGFloat, tint: HUDTint) {
        self.trigger = trigger
        self.rings = rings
        self.radius = radius
        self.tint = tint
    }

    public func body(content: Content) -> some View {
        let count = min(max(rings, 0), 2)
        let a11y = rendering.accessibility
        let moves = !a11y.reduceMotion && rendering.rippleSetting
        content.overlay {
            ZStack {
                ForEach(0..<count, id: \.self) { index in
                    Circle()
                        .strokeBorder(tint.color, lineWidth: 1)
                        .frame(width: radius * 2, height: radius * 2)
                        .keyframeAnimator(initialValue: HUDRippleValues(), trigger: trigger) { view, v in
                            view.scaleEffect(v.scale).opacity(v.opacity)
                        } keyframes: { _ in
                            KeyframeTrack(\.scale) {
                                LinearKeyframe(1, duration: moves ? HUDMotion.rippleGap * Double(index) : 0)
                                CubicKeyframe(moves ? HUDMotion.rippleScale : 1, duration: moves ? 0.9 : 0.16)
                            }
                            KeyframeTrack(\.opacity) {
                                LinearKeyframe(0, duration: moves ? HUDMotion.rippleGap * Double(index) : 0)
                                LinearKeyframe(HUDMotion.rippleOpacity, duration: 0.01)
                                CubicKeyframe(0, duration: moves ? 0.89 : 0.15)
                            }
                        }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

public extension View {
    /// Sends `rings` (one, or two for something urgent) outward from this view when `trigger` changes.
    func hudRipple<T: Equatable & Sendable>(trigger: T, rings: Int = 1, radius: CGFloat = 8, tint: HUDTint = .accent) -> some View {
        modifier(HUDRippleModifier(trigger: trigger, rings: rings, radius: radius, tint: tint))
    }
}

// MARK: - Breathing

public extension BreathGroup {
    /// The opacity keyframes of the group as (duration, target) pairs: for each breath the value
    /// eases down to `1 - (1 - low) * amplitude` over the in-breath and back to 1 over the longer
    /// out-breath. Empty when `count` is 0.
    func opacitySchedule(low: Double) -> [(duration: Double, value: Double)] {
        var out: [(duration: Double, value: Double)] = []
        for i in 0..<count {
            out.append((cycle * inhale, 1 - (1 - low) * amplitude(i)))
            out.append((cycle * (1 - inhale), 1))
        }
        return out
    }
}

/// A finite breath group: after `trigger` changes, the view's opacity takes up to six slow
/// breaths, each shallower than the last, then is still. Reduce Motion or the setting off: lit, still.
public struct HUDBreathModifier<Trigger: Equatable & Sendable>: ViewModifier {
    public var kind: HUDMotion.BreathKind
    public var trigger: Trigger
    @Environment(\.hudRendering) private var rendering

    public init(kind: HUDMotion.BreathKind, trigger: Trigger) {
        self.kind = kind
        self.trigger = trigger
    }

    public func body(content: Content) -> some View {
        let group = rendering.breathes ? HUDMotion.breath(kind, for: rendering.accessibility) : BreathGroup.none
        let schedule = group.opacitySchedule(low: HUDMotion.breathLow)
        if schedule.isEmpty {
            content
        } else {
            content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, opacity in
                view.opacity(opacity)
            } keyframes: { _ in
                KeyframeTrack {
                    for step in schedule {
                        CubicKeyframe(step.value, duration: step.duration)
                    }
                }
            }
        }
    }
}

public extension View {
    /// Breathes once per change of `trigger`: a bounded group, then stillness.
    func hudBreath<T: Equatable & Sendable>(_ kind: HUDMotion.BreathKind = .resting, trigger: T) -> some View {
        modifier(HUDBreathModifier(kind: kind, trigger: trigger))
    }
}
