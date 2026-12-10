import AppKit
import CoreGraphics
import QalmCore
import QuartzCore
import Testing
@testable import QalmIsland

// The Island's motion engine (A2, B4, E1, E2): the springs in closed form, the morph timeline
// sampled at 120 Hz (what Core Animation plays is what is tested), the panel frame rule, and the
// layers the live panel draws with. No window, no real time: a fake clock and `ManualScheduler`.

private let step = IslandMorphTimeline.frameStep

private func random(_ range: ClosedRange<Double>, _ rng: inout SeededGenerator) -> Double { Double.random(in: range, using: &rng) }

/// A notched display with a random cutout (width 100–260, height 28–38, 1x or 2x), its menu bar
/// band as tall as the notch or 1 pt taller.
@MainActor private func randomGeometry(_ rng: inout SeededGenerator) -> IslandGeometry {
    let notchWidth = random(100...260, &rng).rounded(), safeTop = random(28...38, &rng).rounded()
    var screen = notchedScreen(width: 1600, height: 1000, notchMinX: random(500...900, &rng).rounded(), notchWidth: notchWidth,
                               safeTop: safeTop, band: safeTop + (Bool.random(using: &rng) ? 1 : 0))
    screen.scale = Bool.random(using: &rng) ? 2 : 1
    return IslandGeometry(screen: screen)
}

/// A chain of morphs through random forms, retargeted at random times: every timeline, and the
/// times each took over.
@MainActor private func randomChain(_ geometry: IslandGeometry, _ rng: inout SeededGenerator, hops: Int = 3)
    -> [(timeline: IslandMorphTimeline, until: Double)] {
    let forms = IslandMorphFrameTests.forms(geometry)
    var timeline = IslandMorphTimeline(resting: geometry.morphState(for: forms.randomElement(using: &rng)!),
                                       floor: geometry.notchMorphState)
    var chain: [(IslandMorphTimeline, Double)] = []
    var time = 0.0
    for hop in 0..<hops {
        timeline = timeline.retarget(to: geometry.morphState(for: forms.randomElement(using: &rng)!), at: time)
        let next = hop == hops - 1 ? timeline.end : time + random(0.02...0.4, &rng)
        chain.append((timeline, max(next, time)))
        time = max(next, time)
    }
    return chain
}

/// The frames a chain renders, one every 1/120 s, each from the timeline in charge then.
private func frames(_ chain: [(timeline: IslandMorphTimeline, until: Double)]) -> [IslandMorphState] {
    var out: [IslandMorphState] = []
    var t = 0.0
    for (timeline, until) in chain {
        while t <= until + 1e-9 {
            out.append(timeline.sample(at: t).0)
            t += step
        }
    }
    return out
}

/// Checks, by finite differences across the junction at `at`, that `new` continues `old`: the
/// positions just before and just after differ by no more than the motion covers in between, and
/// the velocity measured just before equals the one measured just after, within what the springs'
/// acceleration allows over the step. Components clamped at a bound on either side (the overshoot
/// allowance, the target from above) are skipped: there the motion stops by design. Returns how
/// many components were checked.
@discardableResult
private func junctionIsContinuous(old: IslandMorphTimeline, new: IslandMorphTimeline, at: Double,
                                  sourceLocation: SourceLocation = #_sourceLocation) -> Int {
    let h = 1e-5
    let (before2, _) = old.sample(at: at - 2 * h), (before, _) = old.sample(at: at - h)
    let (after, _) = new.sample(at: at + h), (after2, _) = new.sample(at: at + 2 * h)
    var checked = 0
    for i in 0..<IslandMorphState.count {
        let p0 = Double(before2[i]), p1 = Double(before[i]), q1 = Double(after[i]), q2 = Double(after2[i])
        let allowance = Double(IslandMorphTimeline.overshootAllowance)
        let oldTarget = Double(old.target[i]), newTarget = Double(new.target[i])
        let oldBounds: Set<Double> = [oldTarget, oldTarget + allowance]
        let newBounds: Set<Double> = [newTarget, newTarget + allowance]
        if oldBounds.contains(p0) || oldBounds.contains(p1) || newBounds.contains(q1) || newBounds.contains(q2) { continue }
        let vBefore = (p1 - p0) / h, vAfter = (q2 - q1) / h
        // The springs' largest acceleration here bounds how far a velocity moves over 3h.
        var accel = 0.0
        for spring in [old.spring, new.spring] {
            let w = spring.omega, z = spring.dampingRatio
            let reach: Double = max(abs(p1 - oldTarget), abs(q1 - newTarget))
            let fastest: Double = max(abs(vBefore), abs(vAfter))
            let a: Double = w * w * reach + 2 * z * w * fastest
            accel = max(accel, a)
        }
        let speed = max(abs(vBefore), abs(vAfter))
        let jump: Double = abs(q1 - p1), positionLimit: Double = 2 * h * (speed + accel * 2 * h) + 1e-6
        let change: Double = abs(vAfter - vBefore), velocityLimit: Double = accel * 4 * h + 1e-3 * max(1, speed)
        #expect(jump <= positionLimit, "position jumps at \(at), component \(i)", sourceLocation: sourceLocation)
        #expect(change <= velocityLimit, "velocity jumps at \(at), component \(i)", sourceLocation: sourceLocation)
        checked += 1
    }
    return checked
}

private func near(_ a: CGRect?, _ b: CGRect?) -> Bool {
    guard let a, let b else { return false }
    return abs(a.minX - b.minX) < 1e-9 && abs(a.maxX - b.maxX) < 1e-9 && abs(a.minY - b.minY) < 1e-9 && abs(a.maxY - b.maxY) < 1e-9
}

private func elements(_ path: CGPath) -> [Int32] {
    var types: [Int32] = []
    path.applyWithBlock { types.append($0.pointee.type.rawValue) }
    return types
}

@Suite struct IslandSpringTests {
    @Test func parametersMatchSwiftUI() {
        #expect(abs(IslandMotion.expand.omega - 2 * .pi / 0.40) < 1e-12)
        #expect(abs(IslandMotion.expand.dampingRatio - 0.85) < 1e-12)
        #expect(abs(IslandMotion.contract.omega - 2 * .pi / 0.32) < 1e-12)
        #expect(IslandMotion.contract.dampingRatio == 1)
    }

    @Test func expandBouncesOnceWithinBounds() {
        let peak = stride(from: 0.0, through: 1.0, by: 0.001).map { IslandMotion.expand.progress(at: $0) }.max() ?? 0
        #expect(abs(peak - 1.0063) < 0.0002, "peak \(peak)")
    }

    @Test func contractNeverOvershoots() {
        var last = 0.0
        for t in stride(from: 0.0, through: 1.0, by: 0.001) {
            let p = IslandMotion.contract.progress(at: t)
            #expect(p >= last - 1e-12 && p <= 1 + 1e-12)
            last = p
        }
    }

    @Test func halfwayTimes() {
        let expand = IslandMotion.expand.time(toReach: 0.5), contract = IslandMotion.contract.time(toReach: 0.5)
        #expect(expand > 0.085 && expand < 0.115, "\(expand)")
        #expect(contract > 0.08 && contract < 0.09, "\(contract)")
    }

    @Test func settleTimesAreShortAndTrue() {
        let contract = IslandMotion.contract.settleTime(displacement: 200, velocity: 0)
        let expand = IslandMotion.expand.settleTime(displacement: -200, velocity: 0)
        #expect(contract <= 0.52, "\(contract)")
        #expect(expand <= 0.6, "\(expand)")
        #expect(IslandMotion.contract.settleTime(displacement: 0, velocity: 0) == 0)
        // Settled for good: never again farther or faster than the thresholds.
        var rng = SeededGenerator(seed: 0x5E77_1E)
        for spring in [IslandMotion.expand, IslandMotion.contract] {
            for _ in 0..<200 {
                let d0 = random(-400...400, &rng), v0 = random(-4000...4000, &rng)
                let settle = spring.settleTime(displacement: d0, velocity: v0)
                #expect(settle < IslandSpring.maxSettle)
                for t in stride(from: settle, through: settle + 1, by: 0.002) {
                    let (d, v) = spring.evolve(displacement: d0, velocity: v0, after: t)
                    #expect(abs(d) <= IslandSpring.settledDistance + 1e-9 && abs(v) <= IslandSpring.settledSpeed + 1e-9)
                }
            }
        }
    }

    /// The closed form is the spring: a 1 kHz RK4 integration of x'' = −ω²x − 2ζωx' agrees.
    @Test func closedFormMatchesIntegration() {
        var rng = SeededGenerator(seed: 0xA11C_E5)
        for spring in [IslandMotion.expand, IslandMotion.contract] {
            for _ in 0..<20 {
                let d0 = random(-300...300, &rng), v0 = random(-3000...3000, &rng)
                let w = spring.omega, z = spring.dampingRatio, h = 0.001
                func a(_ x: Double, _ v: Double) -> Double { -w * w * x - 2 * z * w * v }
                var x = d0, v = v0
                for i in 1...800 {
                    let k1x = v, k1v = a(x, v)
                    let k2x = v + h / 2 * k1v, k2v = a(x + h / 2 * k1x, v + h / 2 * k1v)
                    let k3x = v + h / 2 * k2v, k3v = a(x + h / 2 * k2x, v + h / 2 * k2v)
                    let k4x = v + h * k3v, k4v = a(x + h * k3x, v + h * k3v)
                    x += h / 6 * (k1x + 2 * k2x + 2 * k3x + k4x)
                    v += h / 6 * (k1v + 2 * k2v + 2 * k3v + k4v)
                    let exact = spring.evolve(displacement: d0, velocity: v0, after: Double(i) * h)
                    #expect(abs(exact.displacement - x) < 0.01 && abs(exact.velocity - v) < 0.5)
                }
            }
        }
    }
}

@MainActor @Suite struct IslandMorphTests {
    /// A retarget starts exactly where the motion was, at the speed it had: position and velocity
    /// are continuous at every junction, whichever spring takes over. Judged from the outside, by
    /// finite differences across the junction (the old timeline just before it, the new one just
    /// after), not by comparing the new timeline's start with the old one's sample.
    @Test func retargetKeepsPositionAndVelocity() {
        var rng = SeededGenerator(seed: 0x2E7A_26E7)
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let forms = IslandMorphFrameTests.forms(geometry)
        var checked = 0
        for _ in 0..<500 {
            let a = geometry.morphState(for: forms.randomElement(using: &rng)!)
            let b = geometry.morphState(for: forms.randomElement(using: &rng)!)
            let c = geometry.morphState(for: forms.randomElement(using: &rng)!)
            let first = IslandMorphTimeline(resting: a).retarget(to: b, at: 0)
            let at = random(0.01...0.6, &rng)
            let spring = Bool.random(using: &rng) ? IslandMotion.expand : IslandMotion.contract
            let second = first.retarget(to: c, at: at, spring: spring)
            checked += junctionIsContinuous(old: first, new: second, at: at)
        }
        #expect(checked > 300)                                   // not vacuous: most junctions move
    }
    /// The hover reversal (bar at 0, back to the wings at 0.15 s, the bar again at 0.25 s): no
    /// jump at a junction, and no change of step between frames larger than the springs' own
    /// acceleration allows (a position jump of even a point would break it).
    @Test func hoverReversalIsContinuous() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        let wings = geometry.morphState(for: IslandPlanner.liveWings(IslandWingContent(left: 18, right: 40, compactRight: 30, bar: false),
                                                                     leftSpan: nil, rightSpan: nil))
        let bar = geometry.morphState(for: .bezel(IslandPlanner.bezel(notch: notch, frame: geometry.frame, leftSpan: nil,
                                                                      rightSpan: nil)))
        let t0 = IslandMorphTimeline(resting: wings).retarget(to: bar, at: 0)
        let t1 = t0.retarget(to: wings, at: 0.15)
        let t2 = t1.retarget(to: bar, at: 0.25)
        let chain = [(t0, 0.15), (t1, 0.25), (t2, t2.end)]
        let xs = frames(chain).map { Double($0.halfWidth) }
        let travel = Double(abs(bar.halfWidth - wings.halfWidth))
        var speed = 0.0
        for i in 1..<xs.count { speed = max(speed, abs(xs[i] - xs[i - 1]) / step) }
        var accel = 0.0
        for spring in [IslandMotion.expand, IslandMotion.contract] {
            let stiffness: Double = spring.omega * spring.omega * travel
            let damping: Double = 2 * spring.dampingRatio * spring.omega * speed
            accel = max(accel, stiffness + damping)
        }
        let allowed: Double = accel * step * step + 1e-6
        for i in 1..<(xs.count - 1) {
            let change: Double = abs(xs[i + 1] - 2 * xs[i] + xs[i - 1])
            #expect(change <= allowed, "frame \(i)")
        }
        for (old, new, at) in [(t0, t1, 0.15), (t1, t2, 0.25)] {
            #expect(junctionIsContinuous(old: old, new: new, at: at) > 0)
        }
        #expect(t2.end < 2)
    }

    /// A2: every frame of every morph (random forms, random cutouts, random retargets) is
    /// mirror-symmetric about the notch's centerline, fill and content mask alike.
    @Test func everySampledFrameIsSymmetric() {
        var rng = SeededGenerator(seed: 0x5133_E7)
        var checked = 0
        for _ in 0..<60 {
            let geometry = randomGeometry(&rng)
            let hole = geometry.notchMorphState
            for state in frames(randomChain(geometry, &rng)) {
                let outline = IslandOutline.path(state, concave: true)
                let mask = IslandOutline.mask(state, concave: true, hole: hole)
                let box = outline.boundingBoxOfPath
                #expect(abs(box.minX + box.maxX) < 0.01 && abs(box.minY) < 0.01)
                let points = (0..<40).map { _ in
                    CGPoint(x: random(-1...Double(state.halfWidth) + 2, &rng), y: random(-1...Double(state.height) + 2, &rng))
                }
                let broken = points.first { p in
                    let q = CGPoint(x: -p.x, y: p.y)
                    return outline.contains(p) != outline.contains(q)
                        || mask.contains(p, using: .evenOdd) != mask.contains(q, using: .evenOdd)
                }
                #expect(broken == nil, "\(state) at \(String(describing: broken))")
                checked += 1
            }
        }
        #expect(checked > 1000)
    }

    /// Core Animation interpolates only between paths of the same elements: every state of a
    /// display builds the same ones (the pill its own).
    @Test func pathTopologyIsConstant() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        var rng = SeededGenerator(seed: 0x7090)
        let reference = elements(IslandOutline.path(geometry.morphState(for: .closed), concave: true))
        let maskReference = elements(IslandOutline.mask(geometry.morphState(for: .closed), concave: true, hole: geometry.notchMorphState))
        for _ in 0..<40 {
            for state in frames(randomChain(geometry, &rng)) {
                #expect(elements(IslandOutline.path(state, concave: true)) == reference)
                #expect(elements(IslandOutline.mask(state, concave: true, hole: geometry.notchMorphState)) == maskReference)
            }
        }
        let pill = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1600, height: 1000), isMain: true))
        let pillReference = elements(IslandOutline.path(.pillSeed, concave: false))
        let pillChain = IslandMorphTimeline(resting: .pillSeed).retarget(to: pill.morphState(for: .below(ear: 0)), at: 0)
            .retarget(to: pill.morphState(for: .expanded(height: 160)), at: 0.1)
        for state in pillChain.keyframes {
            #expect(elements(IslandOutline.path(state, concave: false)) == pillReference)
        }
    }

    /// B3: the content mask never covers the hardware cutout, at any frame of any morph.
    @Test func noContentUnderTheNotchAtAnyFrame() throws {
        var rng = SeededGenerator(seed: 0xB3B3)
        for _ in 0..<30 {
            let geometry = randomGeometry(&rng)
            let hole = try #require(geometry.notchMorphState)
            let holePath = IslandOutline.path(hole, concave: true)
            var points: [CGPoint] = []
            // Off the grid of whole and half points, so no sample sits exactly on a curve's edge.
            for x in stride(from: -hole.halfWidth + 0.37, through: hole.halfWidth - 0.37, by: 3) {
                for y in stride(from: 0.41, through: hole.height - 0.41, by: 2) where holePath.contains(CGPoint(x: x, y: y)) {
                    points.append(CGPoint(x: x, y: y))
                }
            }
            for state in frames(randomChain(geometry, &rng)) {
                let mask = IslandOutline.mask(state, concave: true, hole: hole)
                let covered = points.first { mask.contains($0, using: .evenOdd) }
                #expect(covered == nil, "\(state) over hole \(hole), at \(String(describing: covered))")
            }
        }
    }

    /// Bounce within bounds: a growing part passes its target by at most the allowance on the
    /// bouncy spring (so it never nears an indicator by more than its clearance) and never on the
    /// critically damped one; a shrinking part never passes its target.
    @Test func overshootStaysWithinBounds() throws {
        var rng = SeededGenerator(seed: 0x0B0B)
        for _ in 0..<100 {
            let geometry = randomGeometry(&rng)
            for (timeline, _) in randomChain(geometry, &rng) {
                let allowance = timeline.spring.bounce > 0 ? IslandMorphTimeline.overshootAllowance : 0
                for state in timeline.keyframes {
                    for i in 0..<IslandMorphState.count {
                        let from = timeline.from[i], target = timeline.target[i]
                        let above = from != target ? from > target : timeline.velocity[i] > 0
                        if above { #expect(state[i] >= target - 1e-9) } else { #expect(state[i] <= target + allowance + 1e-9) }
                    }
                }
            }
        }
        // The card opening from the closed notch: a visible but small bounce.
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let card = geometry.morphState(for: .expanded(height: 160, side: 180))
        let open = IslandMorphTimeline(resting: geometry.morphState(for: .closed)).retarget(to: card, at: 0)
        #expect(open.spring == IslandMotion.expand)
        let openHeights: [CGFloat] = open.keyframes.map { (frame: IslandMorphState) -> CGFloat in frame.height }
        let peak: CGFloat = openHeights.max() ?? 0
        #expect(peak > card.height && peak <= card.height + IslandMorphTimeline.overshootAllowance)
        // Closing it: no overshoot, every frame on the way.
        let close = IslandMorphTimeline(resting: card).retarget(to: geometry.morphState(for: .closed), at: 0)
        #expect(close.spring == IslandMotion.contract)
        let heights: [CGFloat] = close.keyframes.map { (frame: IslandMorphState) -> CGFloat in frame.height }
        #expect(zip(heights.dropFirst(), heights).allSatisfy { $0 <= $1 + 1e-9 })
        #expect(heights.min() == geometry.morphState(for: .closed).height)
    }

    @Test func settleLandsExactlyOnTargetUnderTwoSeconds() {
        var rng = SeededGenerator(seed: 0x5E77)
        for _ in 0..<200 {
            let geometry = randomGeometry(&rng)
            for (timeline, _) in randomChain(geometry, &rng) {
                #expect(timeline.duration < 2)
                #expect(timeline.keyframes.last == timeline.target)
                #expect(timeline.sample(at: timeline.end).0 == timeline.target)
                #expect(abs(timeline.duration / step - Double(timeline.frameCount)) < 1e-6)
            }
        }
    }

    /// C13: at rest the panel is exactly the shape's bounding box, closed exactly the notch.
    @Test func restFrameIsTheShapesBoundingBox() throws {
        for screen in morphScreens {
            let geometry = IslandGeometry(screen: screen)
            for mode in IslandMorphFrameTests.forms(geometry) {
                let rest = IslandPanelPlan.rest(geometry.morphState(for: mode), anchor: geometry.morphAnchor)
                #expect(near(rest, geometry.rect(for: mode)), "\(mode)")
            }
            #expect(near(IslandPanelPlan.rest(geometry.morphState(for: .closed), anchor: geometry.morphAnchor), geometry.notch))
        }
        let pill = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1600, height: 1000), isMain: true))
        #expect(near(IslandPanelPlan.rest(pill.morphState(for: .below(ear: 0)), anchor: pill.morphAnchor), pill.rect(for: .below(ear: 0))))
    }
}

/// The live panel's layers and frame rule, driven on a fake clock (layers only, never a window).
@MainActor @Suite struct IslandMorphDriverTests {
    let scheduler = ManualScheduler()
    let geometry = IslandGeometry(screen: defaultBuiltIn)

    /// A driver at rest on `mode`, at t = 100 s, recording every panel frame and when it was set.
    func makeDriver(at mode: IslandMode = .closed) -> (IslandMorphDriver, PlaceLog) {
        scheduler.advance(by: 100)
        let scheduler = self.scheduler
        let driver = IslandMorphDriver(scheduler: scheduler, now: { scheduler.now })
        let log = PlaceLog()
        driver.placePanel = { log.frames.append((scheduler.now, $0)) }
        driver.jump(to: geometry.morphState(for: mode), geometry: geometry)
        log.frames.removeAll()
        return (driver, log)
    }

    @MainActor final class PlaceLog {
        var frames: [(time: Double, frame: CGRect)] = []
    }

    var card: IslandMode { .expanded(height: 160, side: 180) }

    /// The panel frame at rest on `mode` (equal to `geometry.rect(for:)`, see the morph tests).
    func rest(_ mode: IslandMode) -> CGRect { IslandPanelPlan.rest(geometry.morphState(for: mode), anchor: geometry.morphAnchor) }

    /// The keyframes are the timeline, and the fill and the content mask play them in lockstep at
    /// up to 120 Hz.
    @Test func keyframesAreTheTimelineFrameLocked() throws {
        let (driver, _) = makeDriver()
        let target = geometry.morphState(for: card)
        driver.morph(to: target, reduceMotion: false)
        let timeline = driver.timeline
        let fill = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.morphKey) as? CAKeyframeAnimation)
        let mask = try #require(driver.layers.mask.animation(forKey: IslandMorphLayers.morphKey) as? CAKeyframeAnimation)
        let frames = timeline.keyframes
        let paths = try #require(fill.values as? [CGPath])
        #expect(paths.count == frames.count && frames.count > 30)
        for (path, state) in zip(paths, frames) { #expect(path == IslandOutline.path(state, concave: true)) }
        let times = try #require(fill.keyTimes).map(\.doubleValue)
        for (i, time) in times.enumerated() { #expect(abs(time - Double(i) / Double(times.count - 1)) < 1e-12) }
        #expect(fill.calculationMode == .linear)
        #expect(fill.beginTime == 100 && fill.duration == timeline.duration)
        #expect(fill.preferredFrameRateRange.preferred == 120 && fill.preferredFrameRateRange.maximum == 120)
        #expect(mask.beginTime == fill.beginTime && mask.duration == fill.duration && mask.keyTimes == fill.keyTimes)
        #expect((mask.values as? [CGPath])?.count == paths.count)
        // The model is already the target: what shows once the animation is gone.
        #expect(driver.layers.fill.path == IslandOutline.path(target, concave: true))
        #expect(driver.layers.mask.path == IslandOutline.mask(target, concave: true, hole: geometry.notchMorphState))
    }

    @Test func retargetStartsFromThePresentedState() throws {
        let (driver, _) = makeDriver()
        driver.morph(to: geometry.morphState(for: card), reduceMotion: false)
        let first = driver.timeline
        scheduler.advance(by: 0.1)
        driver.morph(to: geometry.morphState(for: .closed), reduceMotion: false)
        let second = driver.timeline
        let (state, velocity) = first.sample(at: scheduler.now)
        #expect(second.from == state && second.velocity == velocity && second.begin == scheduler.now)
        let fill = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.morphKey) as? CAKeyframeAnimation)
        let firstValue = try #require(fill.values?.first)
        #expect(CFGetTypeID(firstValue as CFTypeRef) == CGPath.typeID)
        #expect(unsafeBitCast(firstValue as AnyObject, to: CGPath.self) == IslandOutline.path(state, concave: true))
        #expect(scheduler.pending == 1)   // the first settle was cancelled
    }

    /// E1: once settled nothing runs: no animation on any layer, no pending one-shot, no timer or
    /// display link anywhere in the engine.
    @Test func idleAfterSettle() {
        let (driver, _) = makeDriver()
        driver.morph(to: geometry.morphState(for: card), reduceMotion: false)
        #expect(driver.isAnimating && driver.layers.isAnimating)
        scheduler.advance(by: driver.timeline.duration)
        #expect(!driver.isAnimating && !driver.layers.isAnimating)
        for layer in [driver.layers.fill, driver.layers.mask, driver.layers.fillRoot, driver.layers.maskRoot] {
            #expect(layer.animationKeys() == nil)
        }
        #expect(scheduler.pending == 0)
        for value in [Mirror(reflecting: driver), Mirror(reflecting: driver.layers)].flatMap(\.children).map(\.value) {
            #expect(!(value is CADisplayLink) && !(value is Timer), "\(value)")
        }
    }

    /// The panel grows (once, before the first frame) to hold every frame of the morph, overshoot
    /// included, and shrinks to exactly the settled shape only once it has settled.
    @Test func panelGrowsFirstAndShrinksAfterSettle() {
        let (driver, log) = makeDriver(at: card)
        let start = driver.panelFrame
        driver.morph(to: geometry.morphState(for: .closed), reduceMotion: false)
        let duration = driver.timeline.duration
        #expect(log.frames.isEmpty)   // shrinking: the old frame holds every frame
        scheduler.advance(by: duration - step)
        #expect(log.frames.isEmpty && driver.panelFrame == start)
        scheduler.advance(by: step)
        #expect(log.frames.map(\.frame) == [rest(.closed)])
        #expect(log.frames.first.map { abs($0.time - (100 + duration)) < 1e-9 } == true)

        log.frames.removeAll()
        let now = scheduler.now
        driver.morph(to: geometry.morphState(for: card), reduceMotion: false)
        let timeline = driver.timeline
        #expect(log.frames.count == 1 && log.frames.first?.time == now)
        let grown = driver.panelFrame
        let anchor = geometry.morphAnchor
        for state in timeline.keyframes { #expect(grown.contains(state.rect(anchor: anchor)), "\(state)") }
        scheduler.advance(by: timeline.duration)
        #expect(log.frames.last?.frame == rest(card))
    }

    /// Interrupted growth: the pending shrink is dropped, the frame grows again only if the new
    /// motion needs more room, and every frame of every timeline stays inside the panel.
    @Test func frameContainsEveryFrameThroughInterruptions() throws {
        var rng = SeededGenerator(seed: 0xF2A3)
        let (driver, _) = makeDriver()
        let forms = IslandMorphFrameTests.forms(geometry)
        let anchor = geometry.morphAnchor
        for _ in 0..<200 {
            driver.morph(to: geometry.morphState(for: forms.randomElement(using: &rng)!), reduceMotion: false)
            let timeline = driver.timeline
            let wait = random(0...0.5, &rng)
            // Every frame the render server plays (the frame at `end` is the target itself).
            for i in 0..<timeline.frameCount where Double(i) * step < wait {
                let sampled = timeline.sample(at: timeline.begin + Double(i) * step).0
                #expect(driver.panelFrame.contains(sampled.rect(anchor: anchor)),
                        "frame \(i) of \(timeline.frameCount): \(sampled), envelope \(timeline.envelope)")
            }
            scheduler.advance(by: wait)
            #expect(scheduler.pending <= 1)
        }
        scheduler.advance(by: 2)
        #expect(!driver.isAnimating && driver.panelFrame == IslandPanelPlan.rest(driver.timeline.target, anchor: anchor))
    }

    /// E2 Reduce Motion: a 0.2 s dissolve from the old shape to the new one, no spring, then idle.
    @Test func reduceMotionCrossFades() throws {
        let (driver, log) = makeDriver()
        let target = geometry.morphState(for: card)
        driver.morph(to: target, reduceMotion: true)
        for layer in [driver.layers.fill, driver.layers.mask] {
            let fade = try #require(layer.animation(forKey: IslandMorphLayers.transitionKey) as? CATransition)
            #expect(fade.type == .fade && fade.duration == IslandMotion.crossFade && fade.beginTime == 100)
            #expect(layer.animation(forKey: IslandMorphLayers.morphKey) == nil)
        }
        #expect(driver.layers.fill.path == IslandOutline.path(target, concave: true))
        #expect(log.frames.map(\.frame) == [rest(card)])   // grown at once
        scheduler.advance(by: IslandMotion.crossFade)
        #expect(!driver.isAnimating && driver.layers.fill.animationKeys() == nil)
        // Back to closed: the old shape stays in the frame for the fade, then the frame shrinks.
        log.frames.removeAll()
        driver.morph(to: geometry.morphState(for: .closed), reduceMotion: true)
        #expect(log.frames.isEmpty)
        scheduler.advance(by: IslandMotion.crossFade)
        #expect(log.frames.map(\.frame) == [rest(.closed)])
    }

    /// The pill leaving: it shrinks to its seed and fades, and the panel leaves once, at settle;
    /// coming back before then cancels the leave.
    @Test func pillFadesOutAndLeavesOnceSettled() throws {
        scheduler.advance(by: 100)
        let pill = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1600, height: 1000), isMain: true))
        let scheduler = self.scheduler
        let driver = IslandMorphDriver(scheduler: scheduler, now: { scheduler.now })
        driver.jump(to: pill.morphState(for: .below(ear: 0)), geometry: pill)
        var left = 0
        driver.morph(to: .pillSeed, reduceMotion: false, opacity: 0, settled: { left += 1 })
        #expect(driver.layers.fill.opacity == 0)
        #expect(driver.layers.fill.animation(forKey: IslandMorphLayers.fadeKey) != nil)
        scheduler.advance(by: 0.05)
        driver.morph(to: pill.morphState(for: .below(ear: 0)), reduceMotion: false, opacity: 1)
        scheduler.advance(by: 2)
        #expect(left == 0 && driver.layers.fill.opacity == 1)
        driver.morph(to: .pillSeed, reduceMotion: false, opacity: 0, settled: { left += 1 })
        scheduler.advance(by: 2)
        #expect(left == 1 && scheduler.pending == 0)
    }
}

/// Whether `path` is mirror-symmetric about x = 0 at `count` seeded points of its box.
private func mirrored(_ path: CGPath, rule: CGPathFillRule = .winding, _ rng: inout SeededGenerator, count: Int = 60) -> Bool {
    let box = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
    guard !box.isNull, box.width > 0 else { return true }
    let reach = max(abs(box.minX), abs(box.maxX))
    for _ in 0..<count {
        let p = CGPoint(x: random(-Double(reach)...Double(reach), &rng), y: random(Double(box.minY)...Double(box.maxY), &rng))
        if path.contains(p, using: rule) != path.contains(CGPoint(x: -p.x, y: p.y), using: rule) { return false }
    }
    return true
}

/// The neck (the card narrower inside the menu bar band beside an indicator) stays symmetric
/// through overshoot: both insets come from one value, clamped alike (#120's lopsided case).
@MainActor @Suite struct IslandNeckSymmetryTests {
    let geometry = IslandGeometry(screen: defaultBuiltIn)
    let necked = IslandMode.expanded(height: 160, side: 120, neck: 40)

    @Test func theNeckStaysSymmetricThroughEveryMorphAndOvershoot() throws {
        var rng = SeededGenerator(seed: 0x4EC4)
        let target = geometry.morphState(for: necked)
        #expect(target.neckInset > 0)   // the case under test has a neck
        let starts: [IslandMode] = [.closed, .expanded(height: 160, side: 120), .expanded(height: 300, side: 140, neck: 10)]
        for start in starts {
            let timeline = IslandMorphTimeline(resting: geometry.morphState(for: start), floor: geometry.notchMorphState)
                .retarget(to: target, at: 0)
            for state in timeline.keyframes {
                #expect(mirrored(IslandOutline.path(state, concave: true), &rng), "\(start) → \(state)")
                #expect(mirrored(IslandOutline.mask(state, concave: true, hole: geometry.notchMorphState), rule: .evenOdd, &rng))
            }
        }
        // The SwiftUI shape's builder mixed linearly past the end (progress 1.08), with the neck
        // given as a left edge and a width: still mirrored.
        let spec = geometry.shape(for: necked)
        let neck = try #require(spec.neck)
        let w = spec.size.width
        for t in stride(from: 0.0, through: 1.08, by: 0.04) {
            let mix = { (a: CGFloat, b: CGFloat) in a + (b - a) * CGFloat(t) }
            let rect = CGRect(x: -w / 2, y: 0, width: w, height: spec.size.height)
            let path = IslandOutline.concave(in: rect, topLeft: 0, topRight: 0, bottom: spec.bottomRadius,
                                             neckMinX: mix(0, neck.minX), neckWidth: mix(w, neck.width),
                                             neckHeight: mix(spec.size.height, neck.height))
            #expect(mirrored(path, &rng, count: 200), "progress \(t)")
        }
    }
}

/// F2 and F3 on every morph frame: the top edge is the screen's top (no gap, no hairline), settled
/// wings are exactly as tall as the notch with its corner radius, and the content area is mirrored.
@MainActor @Suite struct IslandBezelFlushTests {
    @Test(arguments: morphScreens)
    func everyFrameIsFlushWithTheTopAndSettledWingsMatchTheNotch(screen: IslandScreen) throws {
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)
        let closed = geometry.morphState(for: .closed)
        var rng = SeededGenerator(seed: 0xF2F3)
        for _ in 0..<20 {
            for state in frames(randomChain(geometry, &rng)) {
                let box = IslandOutline.path(state, concave: true).boundingBoxOfPath
                #expect(box.minY == 0)                                                   // flush with the top
                #expect(state.height >= closed.height && state.halfWidth >= closed.halfWidth)   // never inside the notch
            }
        }
        let wings = IslandMode.wings(wing: 60, strip: 0)
        let settled = geometry.morphState(for: wings)
        #expect(abs(settled.height - notch.height) < 1e-9)                               // as tall as the notch row
        #expect(abs(settled.bottomRadius - geometry.notchRadius) < 1e-9)                 // concentric with its corners
        let timeline = IslandMorphTimeline(resting: closed, floor: closed).retarget(to: settled, at: 0)
        for state in timeline.keyframes {
            // The wing band (the notch row) is mirrored: equal reach either side of the cutout.
            let mask = IslandOutline.mask(state, concave: true, hole: closed)
            for y in stride(from: 1.0, to: Double(notch.height) - 1, by: 3) {
                for x in stride(from: 0.5, through: Double(state.halfWidth) + 1, by: 2) {
                    let p = CGPoint(x: x, y: y), q = CGPoint(x: -x, y: y)
                    #expect(mask.contains(p, using: .evenOdd) == mask.contains(q, using: .evenOdd))
                }
            }
        }
    }
}

/// G5, G8 and H7 at the engine.
@MainActor @Suite struct IslandMotionStressTests {
    let scheduler = ManualScheduler()
    let geometry = IslandGeometry(screen: defaultBuiltIn)

    func makeDriver() -> IslandMorphDriver {
        scheduler.advance(by: 100)
        let scheduler = self.scheduler
        let driver = IslandMorphDriver(scheduler: scheduler, now: { scheduler.now })
        driver.jump(to: geometry.morphState(for: .closed), geometry: geometry)
        return driver
    }

    var wings: IslandMode { IslandPlanner.liveWings(IslandWingContent(left: 18, right: 40, compactRight: 30, bar: false), leftSpan: nil, rightSpan: nil) }
    var bar: IslandMode {
        .bezel(IslandPlanner.bezel(notch: geometry.notch!, frame: geometry.frame, leftSpan: nil, rightSpan: nil))
    }

    /// Drives `changes` (a target and how long until the next), checking every 1/120 s frame in
    /// between: symmetric, inside the panel, never inside the notch. Then lets it settle and checks
    /// nothing is left: no animation, no pending one-shot, the panel exactly the last shape.
    func run(_ driver: IslandMorphDriver, _ changes: [(IslandMode, Double)], rng: inout SeededGenerator) {
        let anchor = geometry.morphAnchor, closed = geometry.morphState(for: .closed)
        var asymmetric = 0, outside = 0, inside = 0
        for (mode, wait) in changes {
            driver.morph(to: geometry.morphState(for: mode), reduceMotion: false)
            let timeline = driver.timeline
            for i in 0..<timeline.frameCount where Double(i) * step < wait {
                let state = timeline.sample(at: timeline.begin + Double(i) * step).0
                if !driver.panelFrame.contains(state.rect(anchor: anchor)) { outside += 1 }
                if state.height < closed.height || state.halfWidth < closed.halfWidth { inside += 1 }
                if !mirrored(IslandOutline.path(state, concave: true), &rng, count: 12) { asymmetric += 1 }
            }
            scheduler.advance(by: wait)
            #expect(scheduler.pending <= 1)
        }
        #expect(asymmetric == 0 && outside == 0 && inside == 0)
        scheduler.advance(by: 2)
        #expect(!driver.isAnimating && !driver.layers.isAnimating && scheduler.pending == 0)
        #expect(driver.panelFrame == IslandPanelPlan.rest(driver.timeline.target, anchor: anchor))
        #expect(driver.timeline.target == geometry.morphState(for: changes.last!.0))
    }

    @Test func rapidHoverInAndOut() {
        var rng = SeededGenerator(seed: 0x407E)
        let driver = makeDriver()
        driver.morph(to: geometry.morphState(for: wings), reduceMotion: false)
        scheduler.advance(by: 1)
        let changes = (0..<300).map { i in (i % 2 == 0 ? bar : wings, random(0.004...0.06, &rng)) }
        run(driver, changes, rng: &rng)
    }

    /// Key repeat while the wings grow: live levels at a new width every 30 ms.
    @Test func rapidKeyPressesDuringAMorph() {
        var rng = SeededGenerator(seed: 0x4E75)
        let driver = makeDriver()
        let changes = (0..<120).map { _ in
            (IslandMode.wings(wing: CGFloat(random(40...90, &rng)).rounded(), strip: IslandConstants.barStrip), 0.03)
        }
        run(driver, changes, rng: &rng)
    }

    /// A new track while the wings are still opening: a new width mid-expand, then the card, then back.
    @Test func trackChangeDuringExpand() {
        var rng = SeededGenerator(seed: 0x77AC)
        let driver = makeDriver()
        let other = IslandPlanner.liveWings(IslandWingContent(left: 18, right: 70, compactRight: 50, bar: false), leftSpan: nil, rightSpan: nil)
        run(driver, [(wings, 0.05), (other, 0.02), (.expanded(height: 160, side: 180), 0.1),
                     (other, 0.5), (.closed, 1)], rng: &rng)
    }

    /// G5 idle: when the music ends (`IslandMediaSource.graceSeconds` after pausing) the Island
    /// goes back into the notch on the critically damped spring, without overshoot, and idles.
    @Test func idleCollapsesBackIntoTheNotchSmoothly() {
        let driver = makeDriver()
        driver.morph(to: geometry.morphState(for: wings), reduceMotion: false)
        scheduler.advance(by: 1)
        driver.morph(to: geometry.morphState(for: .closed), reduceMotion: false)
        let close = driver.timeline
        #expect(close.spring == IslandMotion.contract)
        let widths = close.keyframes.map(\.halfWidth)
        #expect(zip(widths.dropFirst(), widths).allSatisfy { $0 <= $1 + 1e-9 })   // only inward
        #expect(widths.last == geometry.morphState(for: .closed).halfWidth)
        scheduler.advance(by: close.duration)
        #expect(!driver.isAnimating && driver.layers.fill.animationKeys() == nil && scheduler.pending == 0)
        #expect(driver.panelFrame == IslandPanelPlan.rest(geometry.morphState(for: .closed), anchor: geometry.morphAnchor))
    }

    /// G5 paused: the bars spring from the height they are drawn at down to the flat line (no snap).
    @Test func pausedBarsSettleFlatFromWhereTheyAre() throws {
        let view = IslandMusicVisualTests.bars()
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        let before = view.barHeights
        view.configure(color: .systemGreen, mode: .resting, reduceMotion: false)
        let springs = view.settleAnimations
        #expect(!springs.isEmpty)
        for spring in springs {
            let from = try #require((spring.fromValue as? NSNumber).map { CGFloat($0.doubleValue) } ?? (spring.fromValue as? CGFloat))
            #expect(before.contains { abs($0 - from) < 1e-6 })                      // starts where it was drawn
            #expect((spring.toValue as? NSNumber)?.doubleValue ?? Double(spring.toValue as? CGFloat ?? -1)
                    == Double(IslandWaveformView.restingHeight))
        }
        // Reduce Motion: no spring, a cross-fade.
        let calm = IslandMusicVisualTests.bars()
        calm.configure(color: .systemGreen, mode: .ambient, reduceMotion: true)
        calm.configure(color: .systemGreen, mode: .resting, reduceMotion: true)
        #expect(calm.settleAnimations.isEmpty && calm.isCrossFading)
    }

    /// G8: the Island is opaque black whatever the appearance or accent.
    @Test func theShapeIsAlwaysBlack() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua] {
            var color: CGColor?
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance { color = IslandMorphLayers().fill.fillColor }
            let rgb = try #require(color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil))
            #expect(rgb.components == [0, 0, 0, 1], "\(name)")
        }
    }

    /// G8 Reduce Motion: every shape change is a dissolve; no keyframe, spring or scale is added.
    @Test func reduceMotionNeverSprings() {
        var rng = SeededGenerator(seed: 0x4ED0)
        let driver = makeDriver()
        let forms = IslandMorphFrameTests.forms(geometry)
        for _ in 0..<40 {
            driver.morph(to: geometry.morphState(for: forms.randomElement(using: &rng)!), reduceMotion: true)
            for layer in [driver.layers.fill, driver.layers.mask] {
                for key in layer.animationKeys() ?? [] {
                    #expect(layer.animation(forKey: key) is CATransition || layer.animation(forKey: key) is CABasicAnimation)
                    #expect(!(layer.animation(forKey: key) is CAKeyframeAnimation) && !(layer.animation(forKey: key) is CASpringAnimation))
                }
            }
            #expect(driver.timeline.duration == 0)
            scheduler.advance(by: random(0...0.3, &rng))
        }
        scheduler.advance(by: 1)
        #expect(!driver.isAnimating && scheduler.pending == 0)
    }
}

/// The review fixes on the live layers: interrupted fades start from the screen, the panel and
/// the layers commit together, the grown panel sits on whole pixels, every animation asks 120 Hz,
/// and the layers draw at the display's density.
@MainActor @Suite struct IslandMorphCommitTests {
    let scheduler = ManualScheduler()

    func driver(_ geometry: IslandGeometry, at state: IslandMorphState) -> IslandMorphDriver {
        scheduler.advance(by: 100)
        let scheduler = self.scheduler
        let driver = IslandMorphDriver(scheduler: scheduler, now: { scheduler.now })
        driver.jump(to: state, geometry: geometry)
        return driver
    }

    var pill: IslandGeometry { IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1600, height: 1000), isMain: true)) }

    /// A pill shown again mid-fade-out fades in from the opacity on screen, never from 0 (a blink).
    @Test func aFadeInterruptedMidwayStartsFromThePresentedOpacity() throws {
        let geometry = pill
        let driver = driver(geometry, at: geometry.morphState(for: .below(ear: 0)))
        driver.morph(to: .pillSeed, reduceMotion: false, opacity: 0)
        let out = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.fadeKey) as? CABasicAnimation)
        #expect(isFull(out.preferredFrameRateRange))
        scheduler.advance(by: 0.08)
        driver.layers.presentedOpacity = { _ in 0.37 }           // what the render server shows now
        driver.morph(to: geometry.morphState(for: .below(ear: 0)), reduceMotion: false, opacity: 1)
        let back = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.fadeKey) as? CABasicAnimation)
        #expect((back.fromValue as? Float) == 0.37 && (back.toValue as? Float) == 1)
        #expect(isFull(back.preferredFrameRateRange))
        // With no fade in flight the model is what shows: a new fade starts from it.
        scheduler.advance(by: 2)
        driver.layers.presentedOpacity = { _ in 0.5 }
        driver.morph(to: .pillSeed, reduceMotion: false, opacity: 0)
        let again = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.fadeKey) as? CABasicAnimation)
        #expect((again.fromValue as? Float) == 1)
    }

    /// Reduce Motion: a dissolve is never interrupted. Targets arriving during it keep only the latest,
    /// which dissolves in when the first settles: one follow-up, then nothing pends.
    @Test func aRunningDissolveIsNeverInterruptedAndTheLatestTargetFollows() throws {
        let geometry = pill
        let open = geometry.morphState(for: .below(ear: 0))
        let driver = driver(geometry, at: open)
        driver.morph(to: .pillSeed, reduceMotion: true, opacity: 0)
        let first = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.transitionKey) as? CATransition)
        scheduler.advance(by: 0.05)
        let mid = geometry.morphState(for: .below(ear: 10))
        driver.morph(to: mid, reduceMotion: true, opacity: 1)
        driver.morph(to: open, reduceMotion: true, opacity: 1)
        // Untouched: same transition, same end shape, one timer.
        #expect(driver.layers.fill.animation(forKey: IslandMorphLayers.transitionKey) === first)
        #expect(driver.layers.fill.path == IslandOutline.path(.pillSeed, concave: false))
        #expect(scheduler.pending == 1)
        scheduler.advance(by: IslandMotion.crossFade - 0.05)    // the first settles; the follow-up starts
        let second = try #require(driver.layers.fill.animation(forKey: IslandMorphLayers.transitionKey) as? CATransition)
        #expect(second !== first && second.beginTime > first.beginTime && isFull(second.preferredFrameRateRange))
        #expect(driver.layers.fill.path == IslandOutline.path(open, concave: false))
        #expect(driver.layers.fill.opacity == 1 && scheduler.pending == 1)
        scheduler.advance(by: IslandMotion.crossFade)
        #expect(!driver.isAnimating && scheduler.pending == 0 && driver.layers.fill.animationKeys() == nil)
    }

    /// A spring morph arriving during a dissolve replaces it and the waiting target: the queued shape
    /// never runs, and nothing else follows.
    @Test func aSpringMorphDuringADissolveDropsTheWaitingTarget() {
        let geometry = pill
        let open = geometry.morphState(for: .below(ear: 0))
        let mid = geometry.morphState(for: .below(ear: 10))
        let driver = driver(geometry, at: open)
        driver.morph(to: .pillSeed, reduceMotion: true, opacity: 0)
        var started: [String] = []
        driver.morph(to: mid, reduceMotion: true, opacity: 1, onStart: { started.append("mid") })
        #expect(started.isEmpty)
        driver.morph(to: open, reduceMotion: false, opacity: 1, onStart: { started.append("open") })
        #expect(started == ["open"])
        scheduler.advance(by: 2)
        #expect(started == ["open"])                               // the waiting mid never ran
        #expect(driver.timeline.target == open && driver.layers.fill.path == IslandOutline.path(open, concave: false))
        #expect(!driver.isAnimating && scheduler.pending == 0)
    }

    /// While a target waits behind a dissolve, what is shown with the shape (the content and the hover
    /// area) is held; it follows together with the dissolve that starts, and only the latest runs.
    @Test func contentAndHoverWaitForTheQueuedDissolve() {
        let geometry = pill
        let open = geometry.morphState(for: .below(ear: 0))
        let mid = geometry.morphState(for: .below(ear: 10))
        let driver = driver(geometry, at: open)
        var started: [String] = []
        driver.morph(to: .pillSeed, reduceMotion: true, opacity: 0, onStart: { started.append("seed") })
        #expect(started == ["seed"])                               // nothing waits: it starts at once
        scheduler.advance(by: 0.05)
        driver.morph(to: mid, reduceMotion: true, opacity: 1, onStart: { started.append("mid") })
        driver.morph(to: open, reduceMotion: true, opacity: 1, onStart: { started.append("open") })
        #expect(started == ["seed"])                               // content still matches the current shape
        #expect(driver.layers.fill.path == IslandOutline.path(.pillSeed, concave: false))
        scheduler.advance(by: IslandMotion.crossFade - 0.05)       // the first settles; the latest starts
        #expect(started == ["seed", "open"])
        #expect(driver.layers.fill.path == IslandOutline.path(open, concave: false))
        scheduler.advance(by: IslandMotion.crossFade)
        #expect(started == ["seed", "open"] && scheduler.pending == 0)
    }

    /// A dissolve that interrupts a spring morph starts from the shape on screen (the model takes the
    /// presented shape first), fill and mask both.
    @Test func aDissolveInterruptingAMorphStartsFromThePresentedShape() throws {
        let geometry = pill
        let open = geometry.morphState(for: .below(ear: 0))
        let driver = driver(geometry, at: open)
        driver.morph(to: .pillSeed, reduceMotion: false)
        scheduler.advance(by: 0.05)
        let midway = IslandOutline.path(IslandMorphState(halfWidth: 60, height: 28, ear: 0, bottomRadius: 14, neckInset: 0,
                                                         neckHeight: 0), concave: false)
        var read = 0
        driver.layers.presentedPath = { _ in read += 1; return midway }
        driver.morph(to: open, reduceMotion: true)
        #expect(read == 2)                                         // fill and mask, read before replacing
        #expect(driver.layers.fill.animation(forKey: IslandMorphLayers.morphKey) == nil)
    }

    /// Reduce Motion: the grown panel is on whole pixels and centered on the anchor, like the
    /// spring path's, at every display scale.
    @Test(arguments: [1, 2, 3] as [CGFloat])
    func theReduceMotionPanelIsOnWholePixelsAndCentered(scale: CGFloat) {
        var screen = notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 185, safeTop: 32, band: 33)
        screen.scale = scale
        let geometry = IslandGeometry(screen: screen)
        let anchor = geometry.morphAnchor
        let driver = driver(geometry, at: geometry.morphState(for: .closed))
        let forms = IslandMorphFrameTests.forms(geometry)
        var rng = SeededGenerator(seed: 0xD15 &+ UInt64(scale))
        for _ in 0..<40 {
            let target = geometry.morphState(for: forms.randomElement(using: &rng)!)
            driver.jump(to: geometry.morphState(for: .closed), geometry: geometry)
            let before = driver.panelFrame
            driver.morph(to: target, reduceMotion: true)
            let frame = driver.panelFrame
            guard frame != before else { continue }                 // it already held the target
            for edge in [frame.minX, frame.maxX, frame.minY, frame.maxY] {
                #expect(abs(edge * scale - (edge * scale).rounded()) < 1e-6, "\(edge) at \(scale)x")
            }
            #expect(abs(frame.midX - anchor.x) < 1e-9 && frame.maxY == anchor.y)
            #expect(frame.contains(target.rect(anchor: anchor)))
        }
    }

    /// The panel's frame and the layers it draws change in one commit, the frame first, so the
    /// window and the shape land on the same frame: one commit per morph start and one per settle.
    @Test func thePanelFrameAndTheLayersCommitTogether() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let driver = driver(geometry, at: geometry.morphState(for: .closed))
        var commits = 0, inside = false
        var events: [(commit: Int, inside: Bool, frame: CGRect, rootSize: CGSize)] = []
        driver.commit = IslandFrameCommit { body in
            commits += 1
            inside = true
            body()
            inside = false
        }
        driver.placePanel = { frame in events.append((commits, inside, frame, driver.layers.fillRoot.bounds.size)) }
        driver.morph(to: geometry.morphState(for: .expanded(height: 160)), reduceMotion: false)
        #expect(commits == 1)
        #expect(events.count == 1 && events.allSatisfy { $0.inside && $0.commit == 1 })
        // The layers were laid out for the new frame in that same commit, before the panel moved.
        #expect(events.first.map { $0.rootSize == $0.frame.size } == true)
        #expect(driver.layers.fill.animation(forKey: IslandMorphLayers.morphKey) != nil)
        scheduler.advance(by: driver.timeline.duration)
        #expect(commits == 2 && events.count == 2 && events[1].inside && events[1].commit == 2)
    }

    /// The grown panel (every overshoot frame inside it) has whole-pixel edges and stays centered
    /// on the anchor, on a notch whose center falls between pixels.
    @Test(arguments: [1, 2, 3] as [CGFloat])
    func theGrownPanelIsOnWholePixelsAndCentered(scale: CGFloat) {
        var screen = notchedScreen(width: 1512, height: 982, notchMinX: 663, notchWidth: 185, safeTop: 32, band: 33)
        screen.scale = scale
        let geometry = IslandGeometry(screen: screen)
        let anchor = geometry.morphAnchor
        var rng = SeededGenerator(seed: 0x9E1 &+ UInt64(scale))
        let forms = IslandMorphFrameTests.forms(geometry)
        for _ in 0..<60 {
            let from = geometry.morphState(for: forms.randomElement(using: &rng)!)
            let to = geometry.morphState(for: forms.randomElement(using: &rng)!)
            let timeline = IslandMorphTimeline(resting: from, floor: geometry.notchMorphState).retarget(to: to, at: 0)
            guard let grown = IslandPanelPlan.grow(.null, for: timeline, anchor: anchor, scale: scale) else { continue }
            for edge in [grown.minX, grown.maxX, grown.minY, grown.maxY] {
                #expect(abs(edge * scale - (edge * scale).rounded()) < 1e-6, "\(edge) at \(scale)x")
            }
            #expect(abs(grown.midX - anchor.x) < 1e-9 && grown.maxY == anchor.y)
            for state in timeline.keyframes { #expect(grown.contains(state.rect(anchor: anchor))) }
        }
    }

    /// The layers draw at the display's pixel density, and follow it to another display.
    @Test func theLayersDrawAtTheDisplaysScale() {
        var screen = defaultBuiltIn
        screen.scale = 2
        let retina = IslandGeometry(screen: screen)
        let driver = driver(retina, at: retina.morphState(for: .closed))
        let layers = [driver.layers.fill, driver.layers.mask, driver.layers.fillRoot, driver.layers.maskRoot]
        #expect(layers.allSatisfy { $0.contentsScale == 2 })
        let external = IslandGeometry(screen: plainScreen(CGRect(x: 2000, y: 0, width: 1920, height: 1080)).withScale(1))
        driver.jump(to: external.morphState(for: .closed), geometry: external)
        #expect(layers.allSatisfy { $0.contentsScale == 1 })
    }
}

/// The morph's own rate: 120 Hz preferred and maximum, never under 80.
private func isFull(_ range: CAFrameRateRange) -> Bool {
    range.minimum == 80 && range.maximum == 120 && range.preferred == 120
}

private extension IslandScreen {
    func withScale(_ scale: CGFloat) -> IslandScreen {
        var screen = self
        screen.scale = scale
        return screen
    }
}
