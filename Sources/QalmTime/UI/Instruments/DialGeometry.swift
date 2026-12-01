import CoreGraphics
import Foundation

/// Pure geometry of a round dial of radius `radius` centred at `center` in a y-down space
/// (SwiftUI's). Angles are radians clockwise from 12 o'clock.
struct DialGeometry: Equatable, Sendable {
    var radius: CGFloat
    var center: CGPoint

    init(radius: CGFloat, center: CGPoint? = nil) {
        self.radius = radius
        self.center = center ?? CGPoint(x: radius, y: radius)
    }

    /// A dial filling a square of side `side`.
    init(side: CGFloat) {
        self.init(radius: side / 2)
    }

    struct Tick: Equatable, Sendable {
        var index: Int
        var isMajor: Bool
        var angle: Double
        var outer: CGPoint
        var inner: CGPoint
        var lineWidth: CGFloat
    }

    struct Numeral: Equatable, Sendable {
        var text: String
        var angle: Double
        var position: CGPoint
    }

    // Proportions from the design spec (0.4).
    static let minorTickLength: CGFloat = 0.045
    static let majorTickLength: CGFloat = 0.09
    static let numeralRadius: CGFloat = 0.76
    static let numeralSize: CGFloat = 0.085
    static let arcRadius: CGFloat = 0.93
    static let arcWidth: CGFloat = 0.045
    static let handTail: CGFloat = 0.18
    static let handLength: CGFloat = 0.86
    static let capRadius: CGFloat = 0.035

    /// Angle for a fraction of a full turn (0 at 12, 0.25 at 3 o'clock).
    static func angle(forFraction fraction: Double) -> Double {
        fraction * 2 * .pi
    }

    /// The point at `angle` and distance `distance` from the centre.
    func point(angle: Double, distance: CGFloat) -> CGPoint {
        CGPoint(x: center.x + distance * CGFloat(sin(angle)),
                y: center.y - distance * CGFloat(cos(angle)))
    }

    /// `count` ticks evenly round the dial (60 by default), every `majorEvery`-th one major.
    /// Ticks stand on the outer edge and point inwards.
    func ticks(count: Int = 60, majorEvery: Int = 5) -> [Tick] {
        guard count > 0 else { return [] }
        return (0..<count).map { index in
            let major = majorEvery > 0 && index % majorEvery == 0
            let angle = Double(index) / Double(count) * 2 * .pi
            let length = (major ? Self.majorTickLength : Self.minorTickLength) * radius
            return Tick(index: index, isMajor: major, angle: angle,
                        outer: point(angle: angle, distance: radius),
                        inner: point(angle: angle, distance: radius - length),
                        lineWidth: major ? 2 : 1)
        }
    }

    /// Numerals at 0.76R. `values` go clockwise starting one step after 12 and ending at 12:
    /// `numerals(5, 10, … 60)` puts 60 at the top and 15 at 3 o'clock.
    func numerals(_ values: [Int]) -> [Numeral] {
        guard !values.isEmpty else { return [] }
        let step = 2 * Double.pi / Double(values.count)
        return values.enumerated().map { offset, value in
            let angle = SweepMath.normalized(Double(offset + 1) * step)
            return Numeral(text: "\(value)", angle: angle, position: point(angle: angle, distance: Self.numeralRadius * radius))
        }
    }

    /// Five-step numerals up to `maximum`: 5, 10, … 60.
    func numerals(every step: Int, upTo maximum: Int) -> [Numeral] {
        guard step > 0, maximum >= step else { return [] }
        return numerals(Array(stride(from: step, through: maximum, by: step)))
    }

    var numeralFontSize: CGFloat { Self.numeralSize * radius }

    /// The clockwise angle of `point` around the centre, 0..<2π.
    func angle(of point: CGPoint) -> Double {
        let dx = Double(point.x - center.x)
        let dy = Double(center.y - point.y)
        return SweepMath.normalized(atan2(dx, dy))
    }
}
