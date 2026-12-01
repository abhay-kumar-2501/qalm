import AppKit
import Foundation
import Testing
@testable import QalmTime

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) < tolerance }
private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1e-6) -> Bool { abs(a - b) < tolerance }

@Suite struct DialGeometryTests {
    let dial = DialGeometry(radius: 100)

    @Test func sixtyTicksSixDegreesApartTwelveMajor() {
        let ticks = dial.ticks()
        #expect(ticks.count == 60)
        #expect(ticks.filter(\.isMajor).count == 12)
        #expect(close(ticks[1].angle - ticks[0].angle, 6 * .pi / 180))
        #expect(ticks[0].isMajor && ticks[5].isMajor && !ticks[1].isMajor)
        #expect(ticks[0].lineWidth == 2 && ticks[1].lineWidth == 1)
    }

    @Test func ticksStandOnTheEdgeWithSpecLengths() {
        let ticks = dial.ticks()
        // 12 o'clock: outer at the top edge, a major tick 0.09R long.
        #expect(close(ticks[0].outer.x, 100) && close(ticks[0].outer.y, 0))
        #expect(close(ticks[0].inner.y, 9))
        // 3 o'clock (index 15, major): pointing left from the right edge.
        #expect(close(ticks[15].outer.x, 200) && close(ticks[15].outer.y, 100))
        #expect(close(ticks[15].inner.x, 191))
        // A minor tick is 0.045R.
        let minor = ticks[1]
        let length = hypot(minor.outer.x - minor.inner.x, minor.outer.y - minor.inner.y)
        #expect(close(length, 4.5))
    }

    @Test func numeralsRunClockwiseEndingAtTwelve() {
        let numerals = dial.numerals(every: 5, upTo: 60)
        #expect(numerals.map(\.text) == ["5", "10", "15", "20", "25", "30", "35", "40", "45", "50", "55", "60"])
        let sixty = numerals.last!
        #expect(close(sixty.angle, 0))
        #expect(close(sixty.position.x, 100) && close(sixty.position.y, 24))     // 0.76R from the centre
        let fifteen = numerals[2]
        #expect(close(fifteen.angle, .pi / 2))
        #expect(close(fifteen.position.x, 176) && close(fifteen.position.y, 100))
        #expect(close(dial.numeralFontSize, 8.5))
        #expect(dial.numerals([]).isEmpty)
    }

    @Test func fractionToAngleAndBack() {
        #expect(DialGeometry.angle(forFraction: 0) == 0)
        #expect(close(DialGeometry.angle(forFraction: 0.25), .pi / 2))
        #expect(close(DialGeometry.angle(forFraction: 0.5), .pi))
        #expect(close(dial.angle(of: CGPoint(x: 200, y: 100)), .pi / 2))
        #expect(close(dial.angle(of: CGPoint(x: 100, y: 200)), .pi))
        #expect(close(dial.angle(of: CGPoint(x: 0, y: 100)), 3 * .pi / 2))
        #expect(close(dial.angle(of: CGPoint(x: 100, y: 0)), 0))
    }
}

@Suite struct SweepStateTests {
    @Test func drainingArcFractionAtADate() {
        let arc = SweepState.Arc.draining(until: t0.addingTimeInterval(300), total: 600)
        #expect(arc.fraction(at: t0) == 0.5)
        #expect(arc.fraction(at: t0.addingTimeInterval(150)) == 0.25)
        #expect(arc.fraction(at: t0.addingTimeInterval(400)) == 0)
        #expect(arc.fraction(at: t0.addingTimeInterval(-900)) == 1)
    }

    @Test func fixedFillingAndNoneArcs() {
        #expect(SweepState.Arc.fixed(0.3).fraction(at: t0) == 0.3)
        #expect(SweepState.Arc.fixed(1.4).fraction(at: t0) == 1)
        #expect(SweepState.Arc.none.fraction(at: t0) == nil)
        let filling = SweepState.Arc.filling(since: t0, period: 10)
        #expect(close(filling.fraction(at: t0.addingTimeInterval(2.5))!, 0.25))
        #expect(close(filling.fraction(at: t0.addingTimeInterval(12.5))!, 0.25))
    }

    @Test func countdownHandLandsOnTwelveAtTheEnd() {
        let end = t0.addingTimeInterval(90)
        let hand = SweepState.Hand.sweeping(anchor: end, period: 60)
        #expect(close(hand.angle(at: end)!, 0))
        #expect(close(hand.angle(at: t0)!, .pi))                            // 90 s left: half a turn
        #expect(close(hand.angle(at: end.addingTimeInterval(-15))!, 3 * .pi / 2))
        #expect(hand.remaining(at: t0) == 90)
        #expect(hand.remaining(at: end) == nil)
    }

    @Test func stopwatchHandIsOpenEnded() {
        let hand = SweepState.Hand.sweeping(anchor: t0, period: 60)
        #expect(close(hand.angle(at: t0.addingTimeInterval(15))!, .pi / 2))
        #expect(close(hand.angle(at: t0.addingTimeInterval(75))!, .pi / 2))
        #expect(hand.remaining(at: t0.addingTimeInterval(15)) == nil)
    }

    @Test func pausedAndHiddenHands() {
        #expect(close(SweepState.Hand.fixed(angle: 5 * .pi).angle(at: t0)!, .pi))
        #expect(SweepState.Hand.hidden.angle(at: t0) == nil)
        #expect(!SweepState(arc: .fixed(0.5), hand: .fixed(angle: 1)).isMoving)
        #expect(SweepState(hand: .sweeping(anchor: t0, period: 60)).isMoving)
        #expect(SweepState(arc: .draining(until: t0, total: 1)).isMoving)
    }

    @Test func lowPowerStepsOncePerSecond() {
        let hand = SweepState.Hand.sweeping(anchor: t0, period: 60)
        let smooth = hand.angle(at: t0.addingTimeInterval(10.7))!
        let stepped = hand.angle(at: t0.addingTimeInterval(10.7), stepped: true)!
        #expect(close(stepped, 10 * 6 * .pi / 180))
        #expect(smooth > stepped)
        #expect(close(hand.angle(at: t0.addingTimeInterval(10.99), stepped: true)!, stepped))
        #expect(hand.angle(at: t0.addingTimeInterval(11), stepped: true)! > stepped)
    }
}

@MainActor @Suite struct SweepLayerAnimationTests {
    private func host(now: Date = t0) -> SweepLayerHostView {
        let view = SweepLayerHostView(frame: NSRect(x: 0, y: 0, width: 280, height: 280))
        view.clock = { now }
        return view
    }

    private let running = SweepState(arc: .draining(until: t0.addingTimeInterval(300), total: 600),
                                     hand: .sweeping(anchor: t0.addingTimeInterval(300), period: 60))

    @Test func animatesOnlyWhileActive() {
        let view = host()
        view.update(state: running, active: true)
        #expect(view.arcLayer.animationKeys() == [SweepLayerHostView.arcKey])
        #expect(view.primaryHand.animationKeys() == [SweepLayerHostView.handKey])
        view.update(state: running, active: false)
        #expect(!view.hasAnimations)
        #expect(view.arcLayer.animationKeys() == nil)
        #expect(view.primaryHand.animationKeys() == nil)
        // The pose is set from the dates: half the arc left.
        #expect(close(view.arcLayer.strokeEnd, 0.5))
        view.update(state: running, active: true)
        #expect(view.hasAnimations)
    }

    @Test func pausedOrEndedStateHasNoAnimation() {
        let view = host()
        view.update(state: running, active: true)
        view.update(state: SweepState(arc: .fixed(0.5), hand: .fixed(angle: 1)), active: true)
        #expect(!view.hasAnimations)
        view.update(state: SweepState(), active: true)
        #expect(!view.hasAnimations)
        #expect(view.arcLayer.isHidden && view.primaryHand.isHidden)
    }

    @Test func removedWhenTakenOutOfTheWindow() {
        let view = host()
        view.update(state: running, active: true)
        view.removeAnimations()
        #expect(!view.hasAnimations)
    }

    @Test func countdownSweepEndsAtTwelve() throws {
        let view = host()
        view.update(state: running, active: true)
        let animation = try #require(view.primaryHand.animation(forKey: SweepLayerHostView.handKey) as? CABasicAnimation)
        #expect(animation.duration == 60)
        // 300 s left with the hand at 12 now: exactly five turns, ending at 12.
        #expect(animation.repeatCount == 5)
        let arc = try #require(view.arcLayer.animation(forKey: SweepLayerHostView.arcKey) as? CABasicAnimation)
        #expect(arc.duration == 300)
        #expect(arc.toValue as? Int == 0)
    }

    @Test func reduceMotionHidesHandsButArcsDrain() {
        let view = host()
        view.update(state: running, active: true, reduceMotion: true)
        #expect(view.primaryHand.isHidden)
        #expect(view.primaryHand.animationKeys() == nil)
        #expect(view.arcLayer.animationKeys() == [SweepLayerHostView.arcKey])
    }

    @Test func lowPowerUsesDiscreteSteps() throws {
        let view = host()
        view.update(state: SweepState(hand: .sweeping(anchor: t0, period: 60)), active: true, lowPower: true)
        let animation = try #require(view.primaryHand.animation(forKey: SweepLayerHostView.handKey) as? CAKeyframeAnimation)
        #expect(animation.calculationMode == .discrete)
        #expect(animation.values?.count == 60)
        #expect(animation.repeatCount == 60)
    }

    @Test func sameInputsDoNotReAddAnimations() throws {
        let view = host()
        view.update(state: running, active: true)
        let first = try #require(view.primaryHand.animation(forKey: SweepLayerHostView.handKey))
        view.update(state: running, active: true)
        let second = try #require(view.primaryHand.animation(forKey: SweepLayerHostView.handKey))
        #expect(first === second)
    }
}
