import AppKit
import CoreGraphics
import Foundation
import QalmCore

// The pure numbers behind the bench-instrument panel (design spec 1.3): the header badge, the
// stability dial's needle, the confidence tape's scale and bands, the pad diagram's mapping and
// the signal trace. No views here, so every rule is unit-tested.

// MARK: Header badge

/// The phase badge of the header (1.3 table).
struct ScaleBadge: Equatable {
    var text: String
    var state: MetricState
    var symbol: String

    static func make(phase: ScalePhase, paused: Bool, liftedOff: Bool = false, needsTare: Bool = false) -> ScaleBadge {
        if paused { return ScaleBadge(text: "Paused", state: .caution, symbol: "pause.circle") }
        if liftedOff { return ScaleBadge(text: "Lift-off", state: .caution, symbol: "hand.raised") }
        if needsTare { return ScaleBadge(text: "Press Tare", state: .caution, symbol: "scope") }
        switch phase {
        case .noContact: return ScaleBadge(text: "No contact", state: .caution, symbol: "hand.point.up.left")
        case .settling: return ScaleBadge(text: "Zeroing", state: .caution, symbol: "circle.dotted")
        case .tared: return ScaleBadge(text: "Ready", state: .normal, symbol: "checkmark.circle")
        case .weighing: return ScaleBadge(text: "Settling", state: .caution, symbol: "circle.dotted")
        case .stable: return ScaleBadge(text: "Stable", state: .normal, symbol: "checkmark.seal.fill")
        case .overRange: return ScaleBadge(text: "Over range", state: .warning, symbol: "exclamationmark.triangle.fill")
        }
    }
}

// MARK: Stability dial

enum StabilityDialMath {
    /// The track spans this many degrees, centred on 12 o'clock.
    static let sweep = 240.0

    /// Needle position 0…1 on a log scale of noise ÷ limit: r = 0.1 is far left, r = 1 (the
    /// stability limit) the middle, r = 10 far right. Zero noise or no limit pins it left.
    static func fraction(noise: Double, limit: Double) -> Double {
        guard limit > 0, noise > 0, noise.isFinite, limit.isFinite else { return 0 }
        let r = noise / limit
        return min(max((log10(r) + 1) / 2, 0), 1)
    }

    /// Degrees clockwise from 12 o'clock for a fraction: −120 … +120.
    static func angle(fraction: Double) -> Double {
        (min(max(fraction, 0), 1) - 0.5) * sweep
    }

    static func angle(noise: Double, limit: Double) -> Double {
        angle(fraction: fraction(noise: noise, limit: limit))
    }
}

// MARK: Confidence tape

/// A horizontal gram scale (the old tape's tick rule, generalised to any pair of steps).
enum ScaleTape {
    /// Tick positions (grams) visible within `halfSpan` grams of `centre`, and whether each is major.
    static func ticks(around centre: Double, halfSpan: Double,
                      minor: Double = 2, major: Double = 10) -> [(grams: Double, major: Bool)] {
        guard minor > 0, major > 0, halfSpan >= 0 else { return [] }
        let lowest = ((centre - halfSpan) / minor).rounded(.up) * minor
        var out: [(Double, Bool)] = []
        var index = 0.0
        while true {
            let value = lowest + index * minor
            guard value <= centre + halfSpan + 1e-9 else { break }
            let rounded = (value / major).rounded() * major
            out.append((value, abs(value - rounded) < 1e-6))
            index += 1
        }
        return out
    }
}

enum ConfidenceTapeGeometry {
    static let size = CGSize(width: 548, height: 48)
    static let bandHeight: CGFloat = 20

    /// Points per gram: 8 below 50 g, 4 from 50 to 150 g, 2 above.
    static func pointsPerGram(_ grams: Double) -> CGFloat {
        let g = abs(grams)
        if g < 50 { return 8 }
        if g <= 150 { return 4 }
        return 2
    }

    /// Minor and major tick steps in grams for the same ranges: 1/10, 2/10, 5/50.
    static func steps(_ grams: Double) -> (minor: Double, major: Double) {
        let g = abs(grams)
        if g < 50 { return (1, 10) }
        if g <= 150 { return (2, 10) }
        return (5, 50)
    }

    /// Half-width of the outer (calibration) band: ± x points per gram.
    static func outerHalfWidth(plusMinus: Double?, pointsPerGram: CGFloat) -> CGFloat {
        CGFloat(max(0, plusMinus ?? 0)) * pointsPerGram
    }

    /// Half-width of the inner (live noise) band: 2σ x points per gram.
    static func innerHalfWidth(noise: Double, pointsPerGram: CGFloat) -> CGFloat {
        CGFloat(2 * max(0, noise)) * pointsPerGram
    }

    /// x of `grams` on a tape of `width` centred on `centre`.
    static func x(of grams: Double, centre: Double, width: CGFloat, pointsPerGram: CGFloat) -> CGFloat {
        width / 2 + CGFloat(grams - centre) * pointsPerGram
    }
}

// MARK: Pad diagram

/// Maps normalised contact positions onto the diagram, drawn to the trackpad's true proportion.
struct PadGeometry: Equatable {
    static let frame = CGSize(width: 320, height: 195)
    /// Width ÷ height when the surface is unknown (the target Mac's 121.9 × 74.1 mm).
    static let fallbackRatio = 1.645
    /// Used for drawing sizes when the surface is unknown; mm labels are hidden then.
    static let nominalWidthMillimeters = 121.9
    static let minimumEllipse: CGFloat = 10
    static let maximumEllipse: CGFloat = 60
    static let maximumRing: CGFloat = 34

    var surface: TrackpadSurface?

    var knowsSize: Bool {
        guard let surface else { return false }
        return surface.widthMillimeters > 0 && surface.heightMillimeters > 0
    }

    var ratio: Double {
        guard knowsSize, let surface else { return Self.fallbackRatio }
        return surface.widthMillimeters / surface.heightMillimeters
    }

    /// The pad's rectangle inside the 320 × 195 frame, centred.
    var body: CGRect {
        var width = Self.frame.width
        var height = width / CGFloat(ratio)
        if height > Self.frame.height {
            height = Self.frame.height
            width = height * CGFloat(ratio)
        }
        return CGRect(x: (Self.frame.width - width) / 2, y: (Self.frame.height - height) / 2,
                      width: width, height: height)
    }

    var widthMillimeters: Double {
        guard knowsSize, let surface else { return Self.nominalWidthMillimeters }
        return surface.widthMillimeters
    }

    var heightMillimeters: Double { widthMillimeters / ratio }

    /// Points per millimetre on the diagram (2.63 on the target Mac).
    var k: CGFloat { body.width / CGFloat(widthMillimeters) }

    /// A normalised position (origin bottom-left) as a point in the frame (origin top-left).
    func point(x: Double, y: Double) -> CGPoint {
        let rect = body
        return CGPoint(x: rect.minX + CGFloat(min(max(x, 0), 1)) * rect.width,
                       y: rect.minY + CGFloat(1 - min(max(y, 0), 1)) * rect.height)
    }

    /// The drawn ellipse of a contact: its axes at scale, clamped to 10…60 pt.
    func ellipseSize(majorAxis: Double, minorAxis: Double) -> CGSize {
        CGSize(width: clampEllipse(CGFloat(majorAxis) * k), height: clampEllipse(CGFloat(minorAxis) * k))
    }

    private func clampEllipse(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return Self.minimumEllipse }
        return min(max(value, Self.minimumEllipse), Self.maximumEllipse)
    }

    /// The force ring: ellipse radius + 6 · ln(1 + p/5) pt, capped at 34 pt (and never inside the
    /// ellipse). Heavier presses read as a wider ring, like a contour.
    static func ringRadius(ellipseRadius: CGFloat, pressure: Double) -> CGFloat {
        let grow = 6 * CGFloat(log1p(max(0, pressure.isFinite ? pressure : 0) / 5))
        return max(min(ellipseRadius + grow, maximumRing), ellipseRadius + 1.5)
    }

    /// Where a contact's numbered tag goes: beside the force ring, towards the pad's interior
    /// (away from the nearest edges) and, with several contacts, on the side away from the
    /// centre of pressure so the CoP mark stays clear. The force text extends outwards from it.
    func labelCentre(for point: CGPoint, ring: CGFloat, awayFrom other: CGPoint?) -> CGPoint {
        let rect = body
        var best = CGPoint(x: point.x + ring + 9, y: point.y)
        var bestScore = CGFloat.infinity
        for step in 0..<8 {
            let angle = Double(step) * .pi / 4
            let centre = CGPoint(x: point.x + CGFloat(cos(angle)) * (ring + 9),
                                 y: point.y - CGFloat(sin(angle)) * (ring + 9))
            let box = Self.labelBox(tagCentre: centre, point: point)
            let inside = box.intersection(rect)
            let insideArea = inside.isNull ? 0 : inside.width * inside.height
            var score = (1 - insideArea / (box.width * box.height)) * 1000 + CGFloat(step)   // ties: right first
            if let other {
                let gap = hypot(max(box.minX - other.x, 0, other.x - box.maxX),
                                max(box.minY - other.y, 0, other.y - box.maxY))
                score += max(0, 22 - gap) * 40
            }
            if score < bestScore {
                bestScore = score
                best = centre
            }
        }
        return best
    }

    /// The tag (14 pt circle) and its force text: to the right of the tag, or to the left when
    /// the tag sits left of the contact.
    static func labelBox(tagCentre: CGPoint, point: CGPoint) -> CGRect {
        let width: CGFloat = 76
        let right = tagCentre.x >= point.x - 0.5
        return CGRect(x: right ? tagCentre.x - 7 : tagCentre.x + 7 - width, y: tagCentre.y - 7, width: width, height: 14)
    }

    /// The nine zones, from x and y thirds (y normalised from the bottom).
    static func zoneName(x: Double, y: Double) -> String {
        let column = x < 1.0 / 3 ? 0 : (x < 2.0 / 3 ? 1 : 2)
        let row = y < 1.0 / 3 ? 0 : (y < 2.0 / 3 ? 1 : 2)
        let side = ["left", "centre", "right"][column]
        switch row {
        case 0: return column == 1 ? "lower centre" : "lower \(side)"
        case 2: return column == 1 ? "upper centre" : "upper \(side)"
        default: return side
        }
    }

    /// The diagram's single accessibility value: "2 contacts. Contact 1, 12 grams, lower left. …"
    static func accessibilityValue(_ contacts: [ScaleContact], gain: Double, calibrated: Bool) -> String {
        guard !contacts.isEmpty else { return "No contact." }
        var parts = [contacts.count == 1 ? "1 contact." : "\(contacts.count) contacts."]
        for (index, contact) in contacts.enumerated() {
            let force = Int(contact.grams(gain: gain).rounded())
            let unit = calibrated ? (force == 1 ? "gram" : "grams") : "raw"
            parts.append("Contact \(index + 1), \(force) \(unit), \(zoneName(x: contact.x, y: contact.y)).")
        }
        return parts.joined(separator: " ")
    }

    /// "1 : 1.9": how much smaller than life the diagram is on this display; nil when the display
    /// reports no physical size.
    func ratioText(screenPointsPerMillimeter: Double?) -> String? {
        guard knowsSize, let ppm = screenPointsPerMillimeter, ppm > 0, ppm.isFinite, k > 0 else { return nil }
        return String(format: "1 : %.1f", ppm / Double(k))
    }

    /// "CoP 61.2, 30.4 mm" from the bottom-left corner, or percentages when the size is unknown.
    func centerOfPressureText(_ point: CGPoint) -> String {
        if knowsSize {
            return String(format: "CoP %.1f, %.1f mm", Double(point.x) * widthMillimeters, Double(point.y) * heightMillimeters)
        }
        return String(format: "CoP %.0f%%, %.0f%%", Double(point.x) * 100, Double(point.y) * 100)
    }
}

/// Physical size of the display, through the public `CGDisplayScreenSize`.
@MainActor enum ScreenMetrics {
    /// Screen points per millimetre of `screen`, or nil when the display reports no size.
    static func pointsPerMillimeter(_ screen: NSScreen?) -> Double? {
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let millimeters = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value)).width
        guard millimeters > 0 else { return nil }
        return Double(screen.frame.width) / Double(millimeters)
    }
}

// MARK: Signal trace

enum SignalTraceMath {
    /// y range of the plot: [min − 1, max + 1] g over the finite values; nil when there are none.
    static func range(_ trace: [Float]) -> ClosedRange<Double>? {
        let values = trace.filter { $0.isFinite }
        guard let lo = values.min(), let hi = values.max() else { return nil }
        return (Double(lo) - 1)...(Double(hi) + 1)
    }

    /// Runs of consecutive finite samples as (index, value); NaN splits them (contact lost).
    static func segments(_ trace: [Float]) -> [[(index: Int, value: Double)]] {
        var out: [[(Int, Double)]] = []
        var current: [(Int, Double)] = []
        for (index, value) in trace.enumerated() {
            if value.isFinite {
                current.append((index, Double(value)))
            } else if !current.isEmpty {
                out.append(current)
                current = []
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

// MARK: Calibration fit plot

enum FitPlotMath {
    /// Axis maxima for the plot: the largest raw and known values with 15% headroom.
    static func extent(_ points: [CalibrationPoint], gain: Double?) -> (raw: Double, known: Double) {
        let rawMax = max(points.map(\.raw).max() ?? 1, 1) * 1.15
        let knownMax = max(points.map(\.known).max() ?? 1, (gain ?? 1) * rawMax, 1) * 1.05
        return (rawMax, knownMax)
    }
}
