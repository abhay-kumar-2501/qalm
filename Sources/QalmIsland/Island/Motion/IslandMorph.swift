import CoreGraphics
import Foundation

/// The Island's shape as numbers, every one measured from the notch's centerline and the top of
/// the screen, so any mix of two states (every frame of a morph) is mirror-symmetric by
/// construction. On a display without a notch the same numbers describe the pill (no ear, no neck,
/// `bottomRadius` on all four corners).
struct IslandMorphState: Sendable, Equatable {
    /// Half the width: the reach either side of the centerline.
    var halfWidth: CGFloat
    var height: CGFloat
    /// The concave top ear.
    var ear: CGFloat
    var bottomRadius: CGFloat
    /// How far the neck inside the menu bar band stands in from each side (0: no neck).
    var neckInset: CGFloat
    var neckHeight: CGFloat

    nonisolated static let count = 6

    nonisolated subscript(index: Int) -> CGFloat {
        // A switch, not an array: read six times per frame of every morph, it allocates nothing.
        get {
            switch index {
            case 0: halfWidth
            case 1: height
            case 2: ear
            case 3: bottomRadius
            case 4: neckInset
            default: neckHeight
            }
        }
        set {
            switch index {
            case 0: halfWidth = newValue
            case 1: height = newValue
            case 2: ear = newValue
            case 3: bottomRadius = newValue
            case 4: neckInset = newValue
            default: neckHeight = newValue
            }
        }
    }

    nonisolated var area: CGFloat { 2 * halfWidth * height }

    /// The shape `spec` describes (it is centered on the notch).
    init(spec: IslandShapeSpec, neckHeight: CGFloat) {
        halfWidth = spec.size.width / 2
        height = spec.size.height
        ear = spec.concaveTop ? spec.topRadius : 0
        bottomRadius = spec.bottomRadius
        neckInset = spec.neck.map { max(0, $0.minX) } ?? 0
        self.neckHeight = spec.neck?.height ?? neckHeight
    }

    init(halfWidth: CGFloat, height: CGFloat, ear: CGFloat, bottomRadius: CGFloat, neckInset: CGFloat, neckHeight: CGFloat) {
        self.halfWidth = halfWidth
        self.height = height
        self.ear = ear
        self.bottomRadius = bottomRadius
        self.neckInset = neckInset
        self.neckHeight = neckHeight
    }

    /// Where the hidden pill grows from and shrinks to: a small circle at the pill's top center.
    nonisolated static let pillSeed = IslandMorphState(halfWidth: 14, height: 28, ear: 0, bottomRadius: 14, neckInset: 0,
                                                       neckHeight: 0)

    /// The bounding rectangle (global AppKit) of this state drawn from `anchor`, the top center.
    nonisolated func rect(anchor: CGPoint) -> CGRect {
        CGRect(x: anchor.x - halfWidth, y: anchor.y - height, width: 2 * halfWidth, height: height)
    }
}

extension IslandGeometry {
    /// The top center every shape is drawn from: the notch's center on the top of the screen, or
    /// the pill's top center.
    var morphAnchor: CGPoint {
        if notch != nil { return CGPoint(x: centerX, y: frame.maxY) }
        let pill = self.pill ?? .zero
        return CGPoint(x: pill.midX, y: pill.maxY)
    }

    func morphState(for mode: IslandMode) -> IslandMorphState {
        IslandMorphState(spec: shape(for: mode), neckHeight: notch == nil ? 0 : neckHeight)
    }

    /// The hardware cutout as a shape (the closed state); nil without a notch.
    var notchMorphState: IslandMorphState? { notch == nil ? nil : morphState(for: .closed) }
}

/// One morph, in closed form: from a state and a velocity per component at `begin` (absolute
/// seconds) to `target`, on one spring for every component. A retarget starts a new timeline from
/// this one's exact position and velocity, so the motion never jumps. Sampled every 1/120 s into the
/// keyframes Core Animation plays, and by the tests: what is tested is what renders.
struct IslandMorphTimeline: Sendable, Equatable {
    var begin: Double
    var from: IslandMorphState
    var velocity: [Double]
    var target: IslandMorphState
    var spring: IslandSpring
    /// Settled at `begin + duration`, a whole number of frames; 0 for no motion.
    var duration: Double
    /// No frame goes inside this (the hardware cutout: the shape never shows less than the notch,
    /// and the content mask's hole is always inside the outline); nil for the pill.
    var floor: IslandMorphState?

    nonisolated static let frameStep = 1.0 / 120
    /// A growing part of the shape overshoots its target by at most this on the bouncy spring (so it
    /// never comes nearer than its clearance to an indicator or status item), and never on the
    /// critically damped one; a shrinking part never passes its target.
    nonisolated static let overshootAllowance: CGFloat = 2

    /// Nothing moving: `state` held.
    init(resting state: IslandMorphState, at time: Double = 0, floor: IslandMorphState? = nil) {
        self.floor = floor
        begin = time
        from = state
        velocity = Array(repeating: 0, count: IslandMorphState.count)
        target = state
        spring = IslandMotion.contract
        duration = 0
    }

    init(from: IslandMorphState, velocity: [Double], to target: IslandMorphState, spring: IslandSpring, begin: Double,
         floor: IslandMorphState? = nil) {
        self.floor = floor
        self.begin = begin
        self.from = from
        self.velocity = velocity
        self.target = target
        self.spring = spring
        var settle = 0.0
        for i in 0..<IslandMorphState.count {
            settle = max(settle, spring.settleTime(displacement: Double(from[i] - target[i]), velocity: velocity[i]))
        }
        duration = (settle / Self.frameStep).rounded(.up) * Self.frameStep
        // A sub-threshold remainder still plays one frame, so a retarget from just short of rest
        // keeps its position and velocity at the junction instead of snapping to the target.
        if duration == 0, (0..<IslandMorphState.count).contains(where: { from[$0] != target[$0] || velocity[$0] != 0 }) {
            duration = Self.frameStep
        }
    }

    nonisolated var end: Double { begin + duration }

    /// The spring for a move from `current` to `target`: the bouncy one when the shape grows, the
    /// critically damped one when it shrinks or keeps its size.
    nonisolated static func spring(from current: IslandMorphState, to target: IslandMorphState) -> IslandSpring {
        target.area > current.area ? IslandMotion.expand : IslandMotion.contract
    }

    /// A new timeline to `target` from wherever this one is at `time`, at the velocity it has there.
    func retarget(to target: IslandMorphState, at time: Double, spring: IslandSpring? = nil) -> IslandMorphTimeline {
        let (state, velocity) = sample(at: time)
        return IslandMorphTimeline(from: state, velocity: velocity, to: target,
                                   spring: spring ?? Self.spring(from: state, to: target), begin: time, floor: floor)
    }

    /// The state and velocity at `time` (absolute). Before `begin`: the start; from `end`: the target.
    func sample(at time: Double) -> (IslandMorphState, [Double]) {
        let rest = Array(repeating: 0.0, count: IslandMorphState.count)
        if time >= end { return (target, rest) }
        let t = time - begin
        if t <= 0 { return (from, velocity) }
        var state = target
        var speeds = rest
        let allowance = spring.bounce > 0 ? Double(Self.overshootAllowance) : 0
        for i in 0..<IslandMorphState.count {
            let d0 = Double(from[i] - target[i])
            guard d0 != 0 || velocity[i] != 0 else { continue }
            var (d, v) = spring.evolve(displacement: d0, velocity: velocity[i], after: t)
            // The side it comes in from: from above it never passes the target, from below only
            // by the allowance.
            let above = d0 != 0 ? d0 > 0 : velocity[i] > 0
            if above ? d < 0 : d > allowance {
                d = above ? 0 : allowance
                v = 0
            }
            state[i] = target[i] + CGFloat(d)
            speeds[i] = v
            if let floor, state[i] < floor[i] {
                state[i] = floor[i]
                speeds[i] = 0
            }
        }
        return (state, speeds)
    }

    nonisolated var frameCount: Int { Int((duration / Self.frameStep).rounded()) }

    /// The state at every frame from `begin` to `end`, the last exactly the target.
    var keyframes: [IslandMorphState] {
        let n = frameCount
        guard n > 0 else { return [target] }
        return (0...n).map { i in i == n ? target : sample(at: begin + Double(i) * Self.frameStep).0 }
    }

    /// The largest reach and height any frame takes (overshoot included), for the panel frame.
    var envelope: (halfWidth: CGFloat, height: CGFloat) { Self.envelope(of: keyframes) }

    /// The largest reach and height among `frames` (a morph's keyframes, computed once per morph).
    nonisolated static func envelope(of frames: [IslandMorphState]) -> (halfWidth: CGFloat, height: CGFloat) {
        var halfWidth: CGFloat = 0, height: CGFloat = 0
        for state in frames {
            halfWidth = max(halfWidth, state.halfWidth)
            height = max(height, state.height)
        }
        return (halfWidth, height)
    }
}

/// The panel frame rule (C13 at rest, never a frame per animation frame): before a morph the panel
/// grows, if it must, to hold every frame of it; once the morph has settled it shrinks to exactly
/// the shape's bounding box. Pure.
enum IslandPanelPlan {
    /// The frame to grow to before a morph whose keyframes are `frames` starts, or nil when
    /// `current` already holds it. Rounded outward to the pixel grid at `scale`, by the same amount
    /// on both sides of the anchor, so the window's origin and size are whole pixels and the shape
    /// stays centered in it.
    static func grow(_ current: CGRect, frames: [IslandMorphState], anchor: CGPoint, scale: CGFloat) -> CGRect? {
        let reach = IslandMorphTimeline.envelope(of: frames)
        let needed = outward(IslandMorphState(halfWidth: reach.halfWidth, height: reach.height, ear: 0, bottomRadius: 0,
                                              neckInset: 0, neckHeight: 0).rect(anchor: anchor), anchor: anchor, scale: scale)
        guard !current.isEmpty else { return needed }
        return current.contains(needed) ? nil : current.union(needed)
    }

    /// The frame to grow to before `timeline` starts (its keyframes computed here).
    static func grow(_ current: CGRect, for timeline: IslandMorphTimeline, anchor: CGPoint, scale: CGFloat) -> CGRect? {
        grow(current, frames: timeline.keyframes, anchor: anchor, scale: scale)
    }

    /// `rect` (centered on `anchor.x`, top at `anchor.y`) widened to the pixel grid: the left edge
    /// rounds down and the right edge moves out by the same amount, so the center stays on the
    /// anchor; the bottom rounds down. The anchor is on the half-pixel grid (a notch's center, a
    /// pill's), so the right edge lands on the grid too.
    static func outward(_ rect: CGRect, anchor: CGPoint, scale: CGFloat) -> CGRect {
        let scale = scale > 0 ? scale : 1
        let half = anchor.x - ((anchor.x - rect.width / 2) * scale).rounded(.down) / scale
        let bottom = (rect.minY * scale).rounded(.down) / scale
        return CGRect(x: anchor.x - half, y: bottom, width: 2 * half, height: rect.maxY - bottom)
    }

    /// The frame at rest: the settled shape's bounding box.
    static func rest(_ state: IslandMorphState, anchor: CGPoint) -> CGRect { state.rect(anchor: anchor) }
}
