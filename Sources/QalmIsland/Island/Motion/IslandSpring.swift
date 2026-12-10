import Foundation

/// A damped spring in closed form, with SwiftUI's own parameters: `.spring(duration:bounce:)` and
/// `CASpringAnimation(perceptualDuration:bounce:)` (mass 1, ω0 = 2π / duration, ζ = 1 − bounce).
/// Pure, so the Island's motion is computed exactly (position and velocity at any time) instead of
/// stepped per frame: a retarget starts from the exact state, and tests sample what will render.
struct IslandSpring: Sendable, Equatable {
    /// Perceptual duration, seconds.
    var duration: Double
    /// 0: critically damped (no overshoot); above 0 overshoots a little.
    var bounce: Double

    nonisolated var omega: Double { 2 * Double.pi / duration }
    /// ζ.
    nonisolated var dampingRatio: Double { 1 - max(0, min(bounce, 0.99)) }

    /// The displacement from the target and the velocity `t` seconds after starting at
    /// displacement `d0` with velocity `v0`.
    nonisolated func evolve(displacement d0: Double, velocity v0: Double, after t: Double) -> (displacement: Double, velocity: Double) {
        let t = max(0, t), w = omega, z = dampingRatio
        if z >= 1 - 1e-9 {
            let b = v0 + w * d0, e = exp(-w * t)
            return ((d0 + b * t) * e, (v0 - w * b * t) * e)
        }
        let wd = w * (1 - z * z).squareRoot(), e = exp(-z * w * t)
        let c = cos(wd * t), s = sin(wd * t)
        let b = (v0 + z * w * d0) / wd
        let k = (z * w * v0 + w * w * d0) / wd
        return (e * (d0 * c + b * s), e * (v0 * c - k * s))
    }

    /// How far the spring has gone from rest at `t` (0 to 1, above 1 while it overshoots).
    nonisolated func progress(at t: Double) -> Double { 1 - evolve(displacement: 1, velocity: 0, after: t).displacement }

    /// The first time the spring, from rest, has gone `fraction` (below 1) of the way.
    nonisolated func time(toReach fraction: Double) -> Double {
        // Before its first peak a spring from rest only rises.
        let z = dampingRatio
        var low = 0.0, high = z < 1 - 1e-9 ? Double.pi / (omega * (1 - z * z).squareRoot()) : duration * 4
        for _ in 0..<50 {
            let mid = (low + high) / 2
            if progress(at: mid) < fraction { low = mid } else { high = mid }
        }
        return high
    }

    /// Settled: within half a pixel at 2x and slower than 1/30 pt per frame at 120 Hz.
    nonisolated static let settledDistance = 0.25
    nonisolated static let settledSpeed = 4.0
    /// No transition runs longer than this (Apple's cap for an interface animation).
    nonisolated static let maxSettle = 2.0

    /// When the motion from (`d0`, `v0`) has settled for good: its decay envelope (an upper bound on
    /// the distance and on the speed from then on) is under `settledDistance` and `settledSpeed`.
    nonisolated func settleTime(displacement d0: Double, velocity v0: Double) -> Double {
        let w = omega, z = dampingRatio
        let ed = Self.settledDistance, ev = Self.settledSpeed
        if abs(d0) < ed / 4 && abs(v0) < ev / 4 { return 0 }
        let t: Double
        if z >= 1 - 1e-9 {
            let b = abs(v0 + w * d0)
            t = max(Self.firstBelow(abs(d0), b, w, ed), Self.firstBelow(abs(v0), w * b, w, ev))
        } else {
            let wd = w * (1 - z * z).squareRoot()
            let b = (v0 + z * w * d0) / wd, k = (z * w * v0 + w * w * d0) / wd
            let a = (d0 * d0 + b * b).squareRoot(), av = (v0 * v0 + k * k).squareRoot()
            t = max(0, log(a / ed), log(av / ev)) / (z * w)
        }
        return min(t, Self.maxSettle)
    }

    /// The first time `(a + b·t)·e^(−w·t)` (a, b ≥ 0) stays under `eps`: it rises to one peak and
    /// then only falls, so a bisection after the peak.
    nonisolated private static func firstBelow(_ a: Double, _ b: Double, _ w: Double, _ eps: Double) -> Double {
        func f(_ t: Double) -> Double { (a + b * t) * exp(-w * t) }
        let peak = b > 0 ? max(0, 1 / w - a / b) : 0
        if f(peak) < eps { return peak }
        var low = peak, high = peak + 60 / w
        for _ in 0..<60 {
            let mid = (low + high) / 2
            if f(mid) < eps { high = mid } else { low = mid }
        }
        return high
    }
}
