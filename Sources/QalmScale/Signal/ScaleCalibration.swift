import Foundation

// Calibration (spec 9.5): known masses, a least-squares gain through the origin, a repeatability
// test and the stored record. Pure and unit-tested.

/// Which engine produced the readings a calibration was made with.
public enum ScaleEngine: String, Codable, Sendable, Equatable {
    /// `context.force`: MultitouchSupport contact frames (class X).
    case contactForce
    /// `NSView.pressureChange(with:)` in the panel (class P).
    case pressureEvent

    /// 9.5: the same mass twice may differ by at most this fraction of the larger reading.
    public var repeatabilityLimit: Double { self == .contactForce ? 0.10 : 0.25 }
}

/// One calibration point: a known mass and the net raw force (filtered minus tare, before gain)
/// read while it sat on the pad.
public struct CalibrationPoint: Codable, Sendable, Equatable {
    public var known: Double
    public var raw: Double
    public init(known: Double, raw: Double) {
        self.known = known
        self.raw = raw
    }
}

/// Stored under `scale.calibration` (9.5).
public struct ScaleCalibration: Codable, Sendable, Equatable {
    public var engine: ScaleEngine
    /// MultitouchSupport device family (`TrackpadForceProviding.deviceFamilyID`); nil when the
    /// force path did not report it.
    public var deviceFamilyID: Int?
    /// `TrackpadSurface.label` of the force device, or "built-in trackpad" when unknown.
    public var surface: String
    public var gain: Double
    public var points: [CalibrationPoint]
    public var date: Date
    public var osBuild: String

    public init(engine: ScaleEngine, deviceFamilyID: Int? = nil, surface: String = "built-in trackpad",
                gain: Double, points: [CalibrationPoint], date: Date, osBuild: String) {
        self.engine = engine
        self.deviceFamilyID = deviceFamilyID
        self.surface = surface
        self.gain = gain
        self.points = points
        self.date = date
        self.osBuild = osBuild
    }

    /// Residual of each point in grams: known minus gain x raw.
    public var residuals: [Double] { ScaleFit.residuals(points, gain: gain) }
    /// "± x g over this range" (9.5).
    public var worstResidual: Double { residuals.map(abs).max() ?? 0 }
    public var range: ClosedRange<Double>? {
        guard let lo = points.map(\.known).min(), let hi = points.map(\.known).max() else { return nil }
        return lo...hi
    }

    /// A calibration made on another OS build asks to be re-checked (9.5).
    public func needsRecheck(currentBuild: String) -> Bool { osBuild != currentBuild }
}

public enum ScaleFit {
    /// Gains outside this are almost certainly a bad calibration (a wrong mass, a missed tare).
    public static let plausibleGain: ClosedRange<Double> = 0.2...5
    public static let maxPoints = 5
    /// A point with less net force than this is noise, not a mass.
    public static let minimumRaw = 0.5

    /// Least squares through the origin: gain = sum(known x raw) / sum(raw squared).
    public static func gain(_ points: [CalibrationPoint]) -> Double? {
        let denominator = points.reduce(0) { $0 + $1.raw * $1.raw }
        guard denominator > 1e-9 else { return nil }
        let value = points.reduce(0) { $0 + $1.known * $1.raw } / denominator
        guard value.isFinite, plausibleGain.contains(value) else { return nil }
        return value
    }

    public static func residuals(_ points: [CalibrationPoint], gain: Double) -> [Double] {
        points.map { $0.known - gain * $0.raw }
    }

    public enum Repeatability: Sendable, Equatable {
        case ok(difference: Double)
        case rejected(reason: String)
    }

    /// 9.5: the same mass asked for twice; reject when the raw readings differ by more than the
    /// engine's limit (10%, or 25% on the pressure-event engine).
    public static func repeatability(_ first: Double, _ second: Double, engine: ScaleEngine) -> Repeatability {
        let larger = max(abs(first), abs(second))
        guard larger >= minimumRaw else {
            return .rejected(reason: "The mass barely registered. Press it down with your finger still and try again.")
        }
        let difference = abs(first - second) / larger
        guard difference <= engine.repeatabilityLimit else {
            let percent = Int((difference * 100).rounded())
            let limit = Int((engine.repeatabilityLimit * 100).rounded())
            return .rejected(reason: "The same mass read \(percent)% apart (the limit is \(limit)%). The pad is not repeatable enough here; check the mass, the surface and your finger, then try again.")
        }
        return .ok(difference: difference)
    }
}

/// Reference masses (official mint weights, 9.5) and their diameters, for the to-scale coin
/// ghost in the calibration wizard.
public struct ReferenceMass: Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var grams: Double?
    /// Official diameter in millimetres (the UK £1 across its corners); nil for Custom.
    public var diameterMillimeters: Double? = nil
    public var id: String { name }

    public static let all: [ReferenceMass] = [
        ReferenceMass(name: "US cent (1982 on)", grams: 2.500, diameterMillimeters: 19.05),
        ReferenceMass(name: "US nickel", grams: 5.000, diameterMillimeters: 21.21),
        ReferenceMass(name: "US dime", grams: 2.268, diameterMillimeters: 17.91),
        ReferenceMass(name: "US quarter", grams: 5.670, diameterMillimeters: 24.26),
        ReferenceMass(name: "Euro 50 cent", grams: 7.80, diameterMillimeters: 24.25),
        ReferenceMass(name: "Euro 1", grams: 7.50, diameterMillimeters: 23.25),
        ReferenceMass(name: "Euro 2", grams: 8.50, diameterMillimeters: 25.75),
        ReferenceMass(name: "UK £1 (2017 on)", grams: 8.75, diameterMillimeters: 23.43),
        ReferenceMass(name: "Custom", grams: nil),
    ]

    public static let custom = all[all.count - 1]
}

/// The three-step calibration sheet as a state machine (9.5): tare with the finger alone, place a
/// known mass, repeat the same mass to prove repeatability, then optionally add up to five points
/// in total and finish. The UI feeds it events; it holds no timers and no UI.
public struct CalibrationFlow: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        /// Finger alone on the pad; waits for `TARED`.
        case tare
        /// Choose the mass and place it; waits for `STABLE`.
        case placeMass
        /// Remove it and place the same mass again.
        case repeatMass(known: Double)
        /// Points are in; add another or finish.
        case review
        case finished(ScaleCalibration)
        case rejected(String)
    }

    public private(set) var step: Step = .tare
    public private(set) var points: [CalibrationPoint] = []
    public let engine: ScaleEngine
    private let osBuild: String

    public init(engine: ScaleEngine, osBuild: String) {
        self.engine = engine
        self.osBuild = osBuild
    }

    public var canAddPoint: Bool { points.count < ScaleFit.maxPoints }

    public mutating func tareConfirmed() {
        if case .tare = step { step = .placeMass }
    }

    /// `raw` is the stable net raw force with `known` grams on the pad.
    public mutating func capture(known: Double, raw: Double) {
        guard known > 0 else {
            step = .rejected("Enter the mass in grams first.")
            return
        }
        guard raw >= ScaleFit.minimumRaw else {
            step = .rejected("The mass barely registered. Press it down with your finger still and try again.")
            return
        }
        switch step {
        case .placeMass:
            points.append(CalibrationPoint(known: known, raw: raw))
            // The first mass is asked for twice, to prove the pad repeats.
            step = points.count == 1 ? .repeatMass(known: known) : .review
        case .repeatMass(let expected):
            guard abs(known - expected) < 1e-9, let first = points.first else { return }
            switch ScaleFit.repeatability(first.raw, raw, engine: engine) {
            case .ok:
                points.append(CalibrationPoint(known: known, raw: raw))
                step = .review
            case .rejected(let reason):
                points.removeAll()
                step = .rejected(reason)
            }
        default:
            break
        }
    }

    public mutating func addAnother() {
        if case .review = step, canAddPoint { step = .placeMass }
    }

    public mutating func finish(date: Date = Date()) {
        guard case .review = step else { return }
        guard let gain = ScaleFit.gain(points) else {
            step = .rejected("The points do not fit a straight line through zero. Check that the finger alone was tared and that each mass is the one you entered.")
            return
        }
        step = .finished(ScaleCalibration(engine: engine, gain: gain, points: points, date: date, osBuild: osBuild))
    }

    public mutating func restart() {
        self = CalibrationFlow(engine: engine, osBuild: osBuild)
    }
}

/// The "check against a known mass" test flow: place a mass, read, and say how far off the scale
/// is and whether that is inside what 9.6 promises.
public enum ScaleCheck {
    public struct Result: Sendable, Equatable {
        public var expected: Double
        public var measured: Double
        public var error: Double
        public var tolerance: Double
        public var passes: Bool

        /// One line for the release-check notes.
        public var summary: String {
            let sign = error >= 0 ? "+" : "-"
            return String(format: "%.2f g on the pad, read %.1f g (%@%.1f g, tolerance ±%.1f g): %@",
                          expected, measured, sign, abs(error), tolerance, passes ? "PASS" : "FAIL")
        }
    }

    /// Tolerance follows the acceptance numbers of 9.7 (10 g within 1.5 g, 20 g within 2.5 g) and
    /// the 5% of 9.6 for heavier masses: min(0.5 + 0.1 m, max(2.5, 0.05 m)).
    public static func tolerance(for grams: Double) -> Double {
        min(0.5 + 0.1 * grams, max(2.5, 0.05 * grams))
    }

    public static func evaluate(expected: Double, measured: Double) -> Result {
        let error = measured - expected
        let tolerance = tolerance(for: expected)
        return Result(expected: expected, measured: measured, error: error, tolerance: tolerance,
                      passes: abs(error) <= tolerance)
    }
}

/// The ± shown beside the reading (9.6): from the calibration residuals when there are any,
/// otherwise the wider, uncalibrated figure.
public enum ScaleAccuracy {
    public static func plusMinus(grams: Double, calibration: ScaleCalibration?) -> Double {
        let magnitude = abs(grams)
        if let calibration {
            return max(calibration.worstResidual, 2, 0.05 * magnitude)
        }
        return max(5, 0.10 * magnitude)
    }
}

/// Where the panel opens: the window moves, not the pointer, so the landing zone sits under it.
public enum ScalePlacement {
    /// Bottom-left origin for a panel of `panelSize` whose landing zone centre (in panel
    /// coordinates, bottom-left origin) should sit at `pointer`, kept inside `visible`.
    public static func origin(pointer: CGPoint, zoneCenter: CGPoint, panelSize: CGSize, visible: CGRect) -> CGPoint {
        var x = pointer.x - zoneCenter.x
        var y = pointer.y - zoneCenter.y
        x = min(max(x, visible.minX), max(visible.minX, visible.maxX - panelSize.width))
        y = min(max(y, visible.minY), max(visible.minY, visible.maxY - panelSize.height))
        return CGPoint(x: x, y: y)
    }
}

/// What the "sensor check" shows: the day-1 spike of open point 1, run by the user in the app
/// with a known weight. It keeps counters only, never the frames themselves (9.4).
public struct SensorCheck: Sendable, Equatable {
    public private(set) var frames = 0
    public private(set) var framesWithoutGrams = 0
    public private(set) var maxContacts = 0
    public private(set) var minRaw: Double?
    public private(set) var maxRaw: Double?
    private var firstTime: TimeInterval?
    private var lastTime: TimeInterval?
    private var plateauStart: TimeInterval?
    private var plateauLength: TimeInterval = 0
    private var plateauLevel: Double = 0

    public init() {}

    public mutating func record(time: TimeInterval, raw: Double, contacts: Int, hasGrams: Bool) {
        frames += 1
        if !hasGrams { framesWithoutGrams += 1 }
        maxContacts = max(maxContacts, contacts)
        minRaw = min(minRaw ?? raw, raw)
        if let top = maxRaw, raw > top * 1.005 {
            plateauStart = nil
            plateauLength = 0
        }
        if raw >= (maxRaw ?? raw) { maxRaw = raw }
        if let top = maxRaw, raw >= top * 0.995, top > 5 {
            if plateauStart == nil { plateauStart = time }
            plateauLength = max(plateauLength, time - (plateauStart ?? time))
            plateauLevel = top
        } else {
            plateauStart = nil
        }
        firstTime = firstTime ?? time
        lastTime = time
    }

    /// Frames per second over the observed span.
    public var frameRate: Double? {
        guard let firstTime, let lastTime, lastTime - firstTime > 0.5 else { return nil }
        return Double(frames - 1) / (lastTime - firstTime)
    }

    /// True when the force sat flat within 0.5% of its maximum for more than a second: the sensor
    /// may have saturated there (or the load simply stayed constant).
    public var maybeSaturated: Bool { plateauLength > 1.0 }

    public var reportsGrams: Bool { frames > 0 && framesWithoutGrams == 0 }

    public var report: String {
        guard frames > 0 else { return "No frames arrived. Touch the trackpad with the panel open." }
        var lines = ["frames: \(frames)"]
        if let frameRate { lines.append(String(format: "rate: %.0f Hz", frameRate)) }
        lines.append("reports grams: \(reportsGrams ? "yes" : "no (normalised only)")")
        lines.append("max contacts: \(maxContacts)")
        if let minRaw, let maxRaw {
            lines.append(String(format: "raw force: %.1f to %.1f", minRaw, maxRaw))
        }
        if maybeSaturated { lines.append(String(format: "flat near %.1f for over 1 s: possible saturation", plateauLevel)) }
        return lines.joined(separator: "\n")
    }
}
