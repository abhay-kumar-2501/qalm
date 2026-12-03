import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmScale

// The pure numbers behind the bench-instrument views (spec 1.3).

@Suite struct PadGeometryTests {
    let target = PadGeometry(surface: targetSurface)

    @Test func trueProportionAndScaleOnTheTargetMac() {
        #expect(target.knowsSize)
        #expect(abs(target.ratio - 121.9 / 74.1) < 1e-9)
        #expect(target.body.width == 320)
        #expect(abs(target.body.height - 320 / (121.9 / 74.1)) < 1e-6)       // 194.5 of the 195 frame
        #expect(abs(target.k - 2.625) < 0.01)                                // ≈ 2.63 pt per mm
    }

    @Test func normalisedPositionsMapWithTheYAxisFlipped() {
        let body = target.body
        #expect(target.point(x: 0, y: 0) == CGPoint(x: body.minX, y: body.maxY))       // bottom-left
        #expect(target.point(x: 1, y: 1) == CGPoint(x: body.maxX, y: body.minY))       // top-right
        let middle = target.point(x: 0.5, y: 0.5)
        #expect(abs(middle.x - 160) < 1e-9 && abs(middle.y - 97.5) < 1e-9)
        let low = target.point(x: 0.25, y: 0.1)
        #expect(abs(low.x - 80) < 1e-9)
        #expect(abs(low.y - (body.minY + 0.9 * body.height)) < 1e-9)
        #expect(target.point(x: -1, y: 3) == target.point(x: 0, y: 1))                  // clamped
    }

    @Test func ellipsesAreAtScaleWithAMinimumAndMaximum() {
        let finger = target.ellipseSize(majorAxis: 8.3, minorAxis: 7.2)
        #expect(abs(finger.width - 8.3 * target.k) < 1e-9)
        #expect(abs(finger.height - 7.2 * target.k) < 1e-9)
        #expect(target.ellipseSize(majorAxis: 1, minorAxis: 0).width == PadGeometry.minimumEllipse)
        #expect(target.ellipseSize(majorAxis: 1, minorAxis: 0).height == PadGeometry.minimumEllipse)
        #expect(target.ellipseSize(majorAxis: 90, minorAxis: 30).width == PadGeometry.maximumEllipse)
    }

    @Test func forceRingGrowsLogarithmicallyAndIsCapped() {
        #expect(PadGeometry.ringRadius(ellipseRadius: 10, pressure: 0) == 11.5)            // never inside the ellipse
        let r = PadGeometry.ringRadius(ellipseRadius: 10, pressure: 20)
        #expect(abs(r - (10 + 6 * log1p(4))) < 1e-9)
        #expect(PadGeometry.ringRadius(ellipseRadius: 10, pressure: 1e6) == PadGeometry.maximumRing)
        #expect(PadGeometry.ringRadius(ellipseRadius: 30, pressure: 400) == PadGeometry.maximumRing)
        #expect(PadGeometry.ringRadius(ellipseRadius: 10, pressure: .nan) == 11.5)
    }

    @Test func centreOfPressureIsPressureWeighted() throws {
        let contacts = [ScaleContact(id: 1, x: 0.1, y: 0.2, pressure: 30), ScaleContact(id: 2, x: 0.7, y: 0.6, pressure: 10)]
        let cop = try #require(ScaleContactMath.centerOfPressure(contacts))
        #expect(abs(cop.x - 0.25) < 1e-9 && abs(cop.y - 0.3) < 1e-9)
        #expect(ScaleContactMath.centerOfPressure([]) == nil)
        // No pressure at all: the plain mean.
        let flat = try #require(ScaleContactMath.centerOfPressure(contacts.map { var c = $0; c.pressure = 0; return c }))
        #expect(abs(flat.x - 0.4) < 1e-9)
        #expect(ScaleContactMath.shares(contacts) == [0.75, 0.25])
        #expect(target.centerOfPressureText(CGPoint(x: 0.5, y: 0.25)) == "CoP 61.0, 18.5 mm")
    }

    @Test func nineZoneNames() {
        #expect(PadGeometry.zoneName(x: 0.1, y: 0.1) == "lower left")
        #expect(PadGeometry.zoneName(x: 0.5, y: 0.1) == "lower centre")
        #expect(PadGeometry.zoneName(x: 0.9, y: 0.2) == "lower right")
        #expect(PadGeometry.zoneName(x: 0.2, y: 0.5) == "left")
        #expect(PadGeometry.zoneName(x: 0.5, y: 0.5) == "centre")
        #expect(PadGeometry.zoneName(x: 0.8, y: 0.5) == "right")
        #expect(PadGeometry.zoneName(x: 0.1, y: 0.9) == "upper left")
        #expect(PadGeometry.zoneName(x: 0.5, y: 0.7) == "upper centre")
        #expect(PadGeometry.zoneName(x: 0.99, y: 0.99) == "upper right")
        let contacts = [ScaleContact(id: 1, x: 0.1, y: 0.1, pressure: 12.3), ScaleContact(id: 2, x: 0.5, y: 0.5, pressure: 23.1)]
        #expect(PadGeometry.accessibilityValue(contacts, gain: 1, calibrated: true)
                == "2 contacts. Contact 1, 12 grams, lower left. Contact 2, 23 grams, centre.")
        #expect(PadGeometry.accessibilityValue([], gain: 1, calibrated: true) == "No contact.")
        #expect(PadGeometry.accessibilityValue(Array(contacts.prefix(1)), gain: 1, calibrated: false)
                == "1 contact. Contact 1, 12 raw, lower left.")
    }

    @Test func ratioTextComparesTheDrawingWithLife() {
        // A 14-inch screen: 1512 points across 302 mm is 5 points per mm; 5 ÷ 2.63 ≈ 1.9.
        #expect(target.ratioText(screenPointsPerMillimeter: 1512.0 / 302.0) == "1 : 1.9")
        #expect(target.ratioText(screenPointsPerMillimeter: nil) == nil)
        #expect(target.ratioText(screenPointsPerMillimeter: 0) == nil)
    }

    @Test func unknownSurfaceUsesTheFallbackRatioAndHidesMillimetres() {
        for unknown in [PadGeometry(surface: nil),
                        PadGeometry(surface: TrackpadSurface(isBuiltIn: true, widthMillimeters: 0, heightMillimeters: 0))] {
            #expect(!unknown.knowsSize)
            #expect(unknown.ratio == PadGeometry.fallbackRatio)
            #expect(unknown.body.width == 320)
            #expect(unknown.ratioText(screenPointsPerMillimeter: 5) == nil)
            #expect(unknown.centerOfPressureText(CGPoint(x: 0.5, y: 0.25)) == "CoP 50%, 25%")
        }
        // A tall pad is limited by the frame height instead.
        let tall = PadGeometry(surface: TrackpadSurface(isBuiltIn: false, widthMillimeters: 100, heightMillimeters: 100))
        #expect(tall.body.height == 195 && tall.body.width == 195 && tall.body.minX == 62.5)
    }

    @Test func labelsStayOnThePadAndClearOfTheCentreOfPressure() {
        let body = target.body
        let corner = target.point(x: 0.05, y: 0.05)
        let tag = target.labelCentre(for: corner, ring: 20, awayFrom: nil)
        let box = PadGeometry.labelBox(tagCentre: tag, point: corner)
        #expect(body.contains(box))
        let middle = target.point(x: 0.5, y: 0.5)
        let cop = CGPoint(x: middle.x + 30, y: middle.y)
        let away = target.labelCentre(for: middle, ring: 20, awayFrom: cop)
        let awayBox = PadGeometry.labelBox(tagCentre: away, point: middle)
        #expect(!awayBox.insetBy(dx: -10, dy: -10).contains(cop))
    }
}

@Suite struct StabilityDialMathTests {
    @Test func logMappingPutsTheLimitAtTwelveOClock() {
        #expect(StabilityDialMath.fraction(noise: 0.4, limit: 0.4) == 0.5)
        #expect(abs(StabilityDialMath.fraction(noise: 0.04, limit: 0.4) - 0) < 1e-12)
        #expect(abs(StabilityDialMath.fraction(noise: 4, limit: 0.4) - 1) < 1e-12)
        #expect(abs(StabilityDialMath.fraction(noise: 0.2, limit: 0.4) - (log10(0.5) + 1) / 2) < 1e-12)
        #expect(StabilityDialMath.angle(noise: 0.4, limit: 0.4) == 0)
        #expect(StabilityDialMath.angle(fraction: 0) == -120)
        #expect(StabilityDialMath.angle(fraction: 1) == 120)
    }

    @Test func clampsAndDegenerateInputs() {
        #expect(StabilityDialMath.fraction(noise: 0.001, limit: 0.4) == 0)
        #expect(StabilityDialMath.fraction(noise: 100, limit: 0.4) == 1)
        #expect(StabilityDialMath.fraction(noise: 0, limit: 0.4) == 0)
        #expect(StabilityDialMath.fraction(noise: 1, limit: 0) == 0)
        #expect(StabilityDialMath.fraction(noise: .nan, limit: 1) == 0)
        #expect(StabilityDialMath.angle(fraction: 3) == 120)
        #expect(StabilityDialMath.angle(fraction: -1) == -120)
    }
}

@Suite struct ConfidenceTapeTests {
    @Test func pointsPerGramAndStepsChangeWithTheRange() {
        #expect(ConfidenceTapeGeometry.pointsPerGram(0) == 8)
        #expect(ConfidenceTapeGeometry.pointsPerGram(49.9) == 8)
        #expect(ConfidenceTapeGeometry.pointsPerGram(50) == 4)
        #expect(ConfidenceTapeGeometry.pointsPerGram(150) == 4)
        #expect(ConfidenceTapeGeometry.pointsPerGram(151) == 2)
        #expect(ConfidenceTapeGeometry.steps(20).minor == 1 && ConfidenceTapeGeometry.steps(20).major == 10)
        #expect(ConfidenceTapeGeometry.steps(100).minor == 2 && ConfidenceTapeGeometry.steps(100).major == 10)
        #expect(ConfidenceTapeGeometry.steps(250).minor == 5 && ConfidenceTapeGeometry.steps(250).major == 50)
    }

    @Test func ticksPerRange() {
        let light = ScaleTape.ticks(around: 23.4, halfSpan: 5, minor: 1, major: 10)
        #expect(light.map(\.grams) == [19, 20, 21, 22, 23, 24, 25, 26, 27, 28])
        #expect(light.filter(\.major).map(\.grams) == [20])
        let middle = ScaleTape.ticks(around: 100, halfSpan: 10, minor: 2, major: 10)
        #expect(middle.first?.grams == 90 && middle.last?.grams == 110)
        #expect(middle.filter(\.major).map(\.grams) == [90, 100, 110])
        let heavy = ScaleTape.ticks(around: 240, halfSpan: 40, minor: 5, major: 50)
        #expect(heavy.first?.grams == 200 && heavy.last?.grams == 280)
        #expect(heavy.filter(\.major).map(\.grams) == [200, 250])
        #expect(ScaleTape.ticks(around: 0, halfSpan: 1, minor: 0, major: 10).isEmpty)
    }

    @Test func bandWidths() {
        #expect(ConfidenceTapeGeometry.outerHalfWidth(plusMinus: 2, pointsPerGram: 8) == 16)
        #expect(ConfidenceTapeGeometry.outerHalfWidth(plusMinus: nil, pointsPerGram: 8) == 0)
        #expect(ConfidenceTapeGeometry.innerHalfWidth(noise: 0.12, pointsPerGram: 8) == CGFloat(2 * 0.12) * 8)
        #expect(ConfidenceTapeGeometry.innerHalfWidth(noise: -1, pointsPerGram: 8) == 0)
        #expect(abs(ConfidenceTapeGeometry.x(of: 25, centre: 23, width: 548, pointsPerGram: 8) - 290) < 1e-9)
    }
}

@MainActor @Suite struct ScaleBadgeAndTraceTests {
    @Test func badgeTable() {
        let rows: [(ScalePhase, String, MetricState, String)] = [
            (.noContact, "No contact", .caution, "hand.point.up.left"),
            (.settling, "Zeroing", .caution, "circle.dotted"),
            (.tared, "Ready", .normal, "checkmark.circle"),
            (.weighing, "Settling", .caution, "circle.dotted"),
            (.stable, "Stable", .normal, "checkmark.seal.fill"),
            (.overRange, "Over range", .warning, "exclamationmark.triangle.fill"),
        ]
        for (phase, text, state, symbol) in rows {
            #expect(ScaleBadge.make(phase: phase, paused: false) == ScaleBadge(text: text, state: state, symbol: symbol))
        }
        #expect(ScaleBadge.make(phase: .stable, paused: true) == ScaleBadge(text: "Paused", state: .caution, symbol: "pause.circle"))
        #expect(ScaleBadge.make(phase: .noContact, paused: false, liftedOff: true)
                == ScaleBadge(text: "Lift-off", state: .caution, symbol: "hand.raised"))
        #expect(ScaleBadge.make(phase: .settling, paused: false, needsTare: true)
                == ScaleBadge(text: "Press Tare", state: .caution, symbol: "scope"))
    }

    @Test func traceSegmentsSplitAtGapsAndRangeIgnoresThem() {
        let trace: [Float] = [1, 2, .nan, 5, 6, 7, .nan]
        let segments = SignalTraceMath.segments(trace)
        #expect(segments.count == 2)
        #expect(segments[0].map(\.index) == [0, 1])
        #expect(segments[1].map(\.value) == [5, 6, 7])
        #expect(SignalTraceMath.range(trace) == 0...8)
        #expect(SignalTraceMath.range([.nan]) == nil)
    }

    @Test func firstGuessZoneCentreIsTheDiagramCentre() {
        #expect(ScalePanelView.firstGuessZoneCenter == CGPoint(x: 176, y: 206.5))
        #expect(ScalePanelView.panelSize == CGSize(width: 580, height: 520))
        #expect(ScalePanelView.zoneSize == CGSize(width: 320, height: 195))
    }
}
