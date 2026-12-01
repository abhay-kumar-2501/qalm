import Foundation

// The instrument kit (design spec 0.4). Self-contained: it imports nothing from the rest of
// QalmTime, so it can move to QalmCore unchanged if a second feature needs dials.

/// What a `SweepLayerView` shows: a progress arc and up to two hands, each described by
/// absolute dates so any pose can be recomputed at any moment without drift.
///
/// Angles are radians clockwise from 12 o'clock.
struct SweepState: Equatable, Sendable {
    enum Arc: Equatable, Sendable {
        /// No arc (and no track).
        case none
        /// A fixed fraction of the circle, 0...1.
        case fixed(Double)
        /// Drains linearly to 0 at `until`; `total` seconds is the full circle, so the fraction
        /// at `t` is `(until - t) / total`. (The spec's `.draining(from:until:)`, written with
        /// the total instead of a fraction captured at one moment, so it never drifts.)
        case draining(until: Date, total: Double)
        /// Fills from 0 to 1 every `period` seconds, starting at `since`.
        case filling(since: Date, period: Double)
    }

    enum Hand: Equatable, Sendable {
        case hidden
        case fixed(angle: Double)
        /// One turn per `period` seconds, at 12 o'clock exactly at `anchor` (and every period
        /// before or after it). An anchor in the future is a countdown that stops there; an
        /// anchor in the past is open-ended (the stopwatch).
        case sweeping(anchor: Date, period: Double)
    }

    var arc: Arc = .none
    var hand: Hand = .hidden
    var secondaryHand: Hand = .hidden

    init(arc: Arc = .none, hand: Hand = .hidden, secondaryHand: Hand = .hidden) {
        self.arc = arc
        self.hand = hand
        self.secondaryHand = secondaryHand
    }

    /// Whether anything moves on its own (so an animation is worth adding).
    var isMoving: Bool {
        if case .draining = arc { return true }
        if case .filling = arc { return true }
        if case .sweeping = hand { return true }
        if case .sweeping = secondaryHand { return true }
        return false
    }
}

extension SweepState.Arc {
    /// The fraction of the circle shown at `t`; nil for `.none`.
    func fraction(at t: Date) -> Double? {
        switch self {
        case .none:
            return nil
        case .fixed(let value):
            return min(1, max(0, value))
        case .draining(let until, let total):
            guard total > 0 else { return 0 }
            return min(1, max(0, until.timeIntervalSince(t) / total))
        case .filling(let since, let period):
            guard period > 0 else { return 0 }
            return SweepMath.unit(t.timeIntervalSince(since) / period)
        }
    }
}

extension SweepState.Hand {
    var isHidden: Bool { self == .hidden }

    /// The angle at `t`; nil when hidden. With `stepped`, a sweeping hand moves once per whole
    /// second instead of continuously (Low Power Mode).
    func angle(at t: Date, stepped: Bool = false) -> Double? {
        switch self {
        case .hidden:
            return nil
        case .fixed(let angle):
            return SweepMath.normalized(angle)
        case .sweeping(let anchor, let period):
            guard period > 0 else { return 0 }
            var offset = t.timeIntervalSince(anchor)
            if stepped { offset = offset.rounded(.down) }
            return SweepMath.unit(offset / period) * 2 * .pi
        }
    }

    /// Seconds until the hand stops (a countdown whose anchor is ahead of `t`), nil when it
    /// sweeps without end or does not sweep.
    func remaining(at t: Date) -> Double? {
        guard case .sweeping(let anchor, _) = self else { return nil }
        let left = anchor.timeIntervalSince(t)
        return left > 0 ? left : nil
    }
}

enum SweepMath {
    /// `value` modulo 1, in 0..<1 (also for negative values).
    static func unit(_ value: Double) -> Double {
        let r = value - value.rounded(.down)
        return r >= 1 ? 0 : r
    }

    /// `angle` modulo 2π, in 0..<2π.
    static func normalized(_ angle: Double) -> Double {
        unit(angle / (2 * .pi)) * 2 * .pi
    }
}
