import Foundation

/// One calibration point: the raw step (filtered minus the finger's zero) a known mass produced.
public struct CalibrationPoint: Codable, Sendable, Equatable {
    public var raw: Double
    public var grams: Double

    public init(raw: Double, grams: Double) {
        self.raw = raw
        self.grams = grams
    }
}

/// Raw step → grams (spec 9.5): piecewise-linear through the origin and the calibration points.
///
/// With two or three noisy points it hits each point exactly, is monotone by construction and
/// assumes nothing about the sensor's curve (a saturating fit through two points would let ±3 %
/// noise make the saturation point wild). Beyond the last point it continues with the last
/// segment's slope, clamped to 0.8…1.25 × the overall slope, up to `limit`: 1.5 × the heaviest
/// load, and never less than the uncalibrated 300 g, so calibrating never shortens the range.
public struct ScaleModel: Sendable, Equatable {
    /// The uncalibrated cap, also used by a migrated v2 record (one gain, no linearity check), and
    /// the least range a calibration gives.
    public static let defaultLimit = 300.0
    /// The calibrated range runs to this multiple of the heaviest load measured (at least `defaultLimit`).
    public static let rangeFactor = 1.5
    public static let slopeClamp = 0.8...1.25

    public let points: [CalibrationPoint]
    /// Grams above which there is no number ("Over N g").
    public let limit: Double

    /// Raw ≈ grams, capped at `defaultLimit`.
    public static let uncalibrated = ScaleModel(points: [CalibrationPoint(raw: 100, grams: 100)], limit: defaultLimit)

    /// Raw = grams with no limit, for the engine while calibrating (only the raw ceiling applies).
    public static let calibrating = ScaleModel(points: [CalibrationPoint(raw: 100, grams: 100)], limit: .infinity)

    /// One gain through the origin.
    public static func linear(gain: Double, limit: Double = defaultLimit) -> ScaleModel {
        ScaleModel(points: [CalibrationPoint(raw: 100, grams: 100 * gain)], limit: limit)
    }

    /// `points` must be increasing in both raw and grams (see `CalibrationRecord.isUsable`).
    public init(points: [CalibrationPoint], limit: Double? = nil) {
        self.points = points
        self.limit = limit ?? (points.last.map { max($0.grams * Self.rangeFactor, Self.defaultLimit) } ?? Self.defaultLimit)
    }

    /// Grams for a raw step; 0 for a step at or below 0. Continues past the last point; callers
    /// compare with `limit` for "out of range".
    public func grams(forRaw raw: Double) -> Double {
        guard raw > 0, raw.isFinite, let top = points.last else { return 0 }
        var previous = CalibrationPoint(raw: 0, grams: 0)
        for point in points {
            if raw <= point.raw {
                return previous.grams + (raw - previous.raw) * (point.grams - previous.grams) / (point.raw - previous.raw)
            }
            previous = point
        }
        return top.grams + (raw - top.raw) * extrapolationSlope
    }

    /// The slope past the last point: the last segment's, clamped around the overall slope.
    public var extrapolationSlope: Double {
        guard let top = points.last else { return 1 }
        let before = points.count >= 2 ? points[points.count - 2] : CalibrationPoint(raw: 0, grams: 0)
        let overall = top.grams / top.raw
        let last = (top.grams - before.grams) / (top.raw - before.raw)
        return min(max(last, Self.slopeClamp.lowerBound * overall), Self.slopeClamp.upperBound * overall)
    }

    /// How far the scale can really weigh, as shown ("up to"): `limit`, or less when the raw ceiling
    /// (`ScaleEngine.maxRaw`, finger included) comes first, assuming the firmest finger the zero accepts.
    public var shownLimit: Double {
        min(limit, grams(forRaw: ScaleEngine.maxRaw - ScaleEngine.maxZeroRaw))
    }

    /// True past `rangeFactor` × the heaviest calibration point: that reading is extrapolated, so it
    /// is shown as approximate.
    public func isExtrapolated(grams: Double) -> Bool {
        guard let top = points.last else { return true }
        return grams > top.grams * Self.rangeFactor
    }

    /// True when `raw` reads above `limit` (scaled by `factor`, for an exit hysteresis).
    public func isOver(raw: Double, factor: Double = 1) -> Bool { grams(forRaw: raw) > limit * factor }
}
