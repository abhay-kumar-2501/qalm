import Foundation

// Signal processing for the trackpad scale (spec 9.2 and 9.3). Everything here is a pure value
// type driven by timestamped samples, so the recorded frame files in the tests replay it
// deterministically. Nothing in this file touches the force stream, a timer or the UI.

/// The states of 9.2.
public enum ScalePhase: String, Sendable, Equatable, CaseIterable {
    case noContact, settling, tared, weighing, stable, overRange
}

/// One frame reduced to what the processor needs.
public struct ScaleSample: Sendable, Equatable {
    /// Seconds, any origin; only differences matter.
    public var time: TimeInterval
    /// Raw force: the sum over all contacts in the frame (9.3). Grams on the contact engine.
    public var raw: Double
    /// Fingers or conductive contacts on the pad. Zero means contact was lost.
    public var contacts: Int

    public init(time: TimeInterval, raw: Double, contacts: Int) {
        self.time = time
        self.raw = raw
        self.contacts = contacts
    }
}

/// Every threshold of 9.3 in one place.
public struct ScaleConfig: Sendable, Equatable {
    /// Raw force above this reads OVER RANGE. 300 g until the day-1 spike measures saturation.
    public var maxRaw: Double = 300
    /// Net = (filtered - tare) x gain.
    public var gain: Double = 1
    public var medianWindow = 9
    public var emaAlpha = 0.2
    /// Stability: standard deviation over this window...
    public var stableWindow: TimeInterval = 0.6
    /// ...must stay under max(floor, fraction x reading).
    public var stableFloorGrams = 0.4
    public var stableFraction = 0.02
    /// The finger alone must be stable this long before it becomes the zero.
    public var settleHold: TimeInterval = 0.5
    /// Net force above this leaves `tared` (an object arrived).
    public var weighThreshold = 0.8
    /// Net force under this returns to `tared` (the object left).
    public var removeThreshold = 0.5
    /// Time constant of the drift guard while tared with nothing on the pad.
    public var driftTimeConstant: TimeInterval = 5
    /// Leaves OVER RANGE once the filtered force is under maxRaw x this.
    public var overRangeRelease = 0.95

    public init() {}
}

/// What the panel shows for one processed sample.
public struct ScaleReading: Sendable, Equatable {
    public var time: TimeInterval
    public var phase: ScalePhase
    /// Filtered raw force (median of 9, then exponential average), before the tare.
    public var filtered: Double
    /// The zero, or nil until the finger alone has settled.
    public var tare: Double?
    /// (filtered - tare) x gain. Zero while there is no tare.
    public var net: Double
    public var contacts: Int
    public var isStable: Bool
    /// Standard deviation of the filtered force over the stability window x |gain|, in grams.
    public var noise: Double = 0
    /// What `noise` must stay under to count as stable: max(floor, fraction x |reading|).
    public var noiseLimit: Double = 0
    /// 0…1 towards the next settled state: while `settling`, time held steady ÷ `settleHold`;
    /// while `weighing`, window span ÷ (0.9 x `stableWindow`); 1 while `tared` or `stable`.
    public var settleProgress: Double = 0

    public static let empty = ScaleReading(time: 0, phase: .noContact, filtered: 0, tare: nil, net: 0,
                                           contacts: 0, isStable: false)
}

public struct ScaleProcessor: Sendable {
    public private(set) var config: ScaleConfig
    public private(set) var phase: ScalePhase = .noContact
    public private(set) var tare: Double?
    public private(set) var last: ScaleReading = .empty
    /// The finger left the pad after contact, so the old zero is gone and the next zero must come
    /// from an explicit `retare()`. Without this, the finger coming back with the item already on
    /// the pad was auto-zeroed together with the item and the scale read 0 g for good.
    public private(set) var needsTare = false

    private var recent: [Double] = []
    private var average: Double?
    private var window: [Stability.Point] = []
    private var settledSince: TimeInterval?
    private var lastTime: TimeInterval?

    public init(config: ScaleConfig = ScaleConfig()) {
        self.config = config
    }

    public mutating func setGain(_ gain: Double) { config.gain = gain }
    public mutating func setMaxRaw(_ maxRaw: Double) { config.maxRaw = maxRaw }

    /// Forgets the filters, the tare and any pending lift-off (panel reopened, calibration changed).
    public mutating func reset() {
        resetSignal()
        needsTare = false
    }

    private mutating func resetSignal() {
        recent.removeAll(keepingCapacity: true)
        average = nil
        window.removeAll(keepingCapacity: true)
        settledSince = nil
        lastTime = nil
        tare = nil
        phase = .noContact
        last = .empty
    }

    /// T or Space: whatever is on the pad now becomes zero.
    public mutating func retare() {
        guard let average, phase != .noContact, phase != .overRange else { return }
        tare = average
        phase = .tared
        needsTare = false
        window.removeAll(keepingCapacity: true)
        settledSince = nil
        last = ScaleReading(time: last.time, phase: .tared, filtered: average, tare: average, net: 0,
                            contacts: last.contacts, isStable: false)
    }

    @discardableResult
    public mutating func ingest(_ sample: ScaleSample) -> ScaleReading {
        let dt = lastTime.map { max(0, sample.time - $0) } ?? 0
        lastTime = sample.time

        guard sample.contacts > 0 else {
            // A lift-off after contact: the zero is lost and must be taken again by hand.
            if phase != .noContact { needsTare = true }
            resetSignal()
            lastTime = sample.time
            last = ScaleReading(time: sample.time, phase: .noContact, filtered: 0, tare: nil, net: 0,
                                contacts: 0, isStable: false)
            return last
        }

        // Display filter: median of the last N frames, then an exponential average.
        recent.append(sample.raw)
        if recent.count > config.medianWindow { recent.removeFirst(recent.count - config.medianWindow) }
        let median = Self.median(recent)
        let filtered = average.map { $0 + config.emaAlpha * (median - $0) } ?? median
        average = filtered
        window.append(Stability.Point(time: sample.time, value: filtered))
        while let first = window.first, sample.time - first.time > config.stableWindow { window.removeFirst() }

        if phase == .noContact { phase = .settling; settledSince = nil }

        // Over range, with a little hysteresis so the digits do not flicker at the limit.
        if phase == .overRange {
            if filtered < config.maxRaw * config.overRangeRelease {
                phase = tare == nil ? .settling : .weighing
                window = [Stability.Point(time: sample.time, value: filtered)]
            } else {
                return publish(sample, filtered: filtered, stable: false)
            }
        } else if filtered > config.maxRaw {
            phase = .overRange
            return publish(sample, filtered: filtered, stable: false)
        }

        let net = tare.map { (filtered - $0) * config.gain } ?? 0
        switch phase {
        case .settling:
            if isStable(reading: filtered) {
                let since = settledSince ?? sample.time
                settledSince = since
                // After a lift-off the pad may already carry the item, so only an explicit
                // `retare()` sets the zero; the first touch after opening still zeroes by itself.
                if !needsTare, sample.time - since >= config.settleHold {
                    tare = filtered
                    phase = .tared
                    settledSince = nil
                }
            } else {
                settledSince = nil
            }
        case .tared:
            if net > config.weighThreshold {
                // An object arrived. Judge stability only on what happens from here on, or the
                // flat finger-only samples already in the window would make a step look steady.
                phase = .weighing
                window = [Stability.Point(time: sample.time, value: filtered)]
            } else if dt > 0, let current = tare {
                // Drift guard: follow slow change so a relaxing finger does not read as weight.
                let step = 1 - exp(-dt / config.driftTimeConstant)
                tare = current + (filtered - current) * step
            }
        case .weighing:
            if net < config.removeThreshold {
                phase = .tared
            } else if isStable(reading: net) {
                phase = .stable
            }
        case .stable:
            if net < config.removeThreshold {
                phase = .tared
            } else if !isStable(reading: net) {
                phase = .weighing
            }
        case .noContact, .overRange:
            break
        }
        return publish(sample, filtered: filtered, stable: phase == .stable)
    }

    private mutating func publish(_ sample: ScaleSample, filtered: Double, stable: Bool) -> ScaleReading {
        let net = (phase == .overRange || tare == nil) ? 0 : (filtered - (tare ?? 0)) * config.gain
        last = ScaleReading(time: sample.time, phase: phase, filtered: filtered, tare: tare, net: net,
                            contacts: sample.contacts, isStable: stable)
        if phase != .overRange {
            let reading = tare == nil ? filtered : net
            last.noise = Stability.deviation(window, gain: config.gain)
            last.noiseLimit = max(config.stableFloorGrams, config.stableFraction * abs(reading))
        }
        last.settleProgress = settleProgress(at: sample.time)
        return last
    }

    /// See `ScaleReading.settleProgress`.
    private func settleProgress(at time: TimeInterval) -> Double {
        switch phase {
        case .settling:
            guard !needsTare, let since = settledSince, config.settleHold > 0 else { return 0 }
            return min(max((time - since) / config.settleHold, 0), 1)
        case .weighing:
            guard let first = window.first, let lastPoint = window.last, config.stableWindow > 0 else { return 0 }
            return min(max((lastPoint.time - first.time) / (0.9 * config.stableWindow), 0), 1)
        case .tared, .stable:
            return 1
        case .noContact, .overRange:
            return 0
        }
    }

    /// 9.3: standard deviation over the window under max(0.4 g, 2% of the reading). The window
    /// must actually span (almost) its full length, or a single sample would always pass.
    private func isStable(reading: Double) -> Bool {
        Stability.isStable(window, window: config.stableWindow, gain: config.gain,
                           reading: reading, floorGrams: config.stableFloorGrams, fraction: config.stableFraction)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}

public enum Stability {
    public struct Point: Sendable, Equatable {
        public var time: TimeInterval
        public var value: Double
        public init(time: TimeInterval, value: Double) {
            self.time = time
            self.value = value
        }
    }

    /// `samples` are filtered raw values with timestamps, oldest first. The deviation is scaled
    /// by `gain` so the threshold is in the same unit as the displayed reading.
    public static func isStable(_ samples: [Point], window: TimeInterval, gain: Double,
                                reading: Double, floorGrams: Double, fraction: Double) -> Bool {
        guard samples.count >= 3, let first = samples.first, let last = samples.last,
              last.time - first.time >= window * 0.9 else { return false }
        return deviation(samples, gain: gain) < max(floorGrams, fraction * abs(reading))
    }

    /// Standard deviation of the samples' values scaled by |gain|: the noise in display units.
    public static func deviation(_ samples: [Point], gain: Double) -> Double {
        standardDeviation(samples.map(\.value)) * abs(gain)
    }

    public static func standardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot()
    }
}

// MARK: Formatting

public enum ScaleUnit: String, Codable, Sendable, CaseIterable, Equatable {
    case grams = "g", ounces = "oz", carats = "ct"

    public static let gramsPerOunce = 28.349523125
    /// The metric carat.
    public static let gramsPerCarat = 0.2

    /// U: g → oz → ct → g.
    public var next: ScaleUnit {
        switch self {
        case .grams: .ounces
        case .ounces: .carats
        case .carats: .grams
        }
    }

    /// Sentence-case name for pickers.
    public var title: String {
        switch self {
        case .grams: "Grams"
        case .ounces: "Ounces"
        case .carats: "Carats"
        }
    }

    /// Spoken unit for VoiceOver.
    public var spoken: String {
        switch self {
        case .grams: "grams"
        case .ounces: "ounces"
        case .carats: "carats"
        }
    }

    public func value(fromGrams grams: Double) -> Double {
        switch self {
        case .grams: grams
        case .ounces: grams / Self.gramsPerOunce
        case .carats: grams / Self.gramsPerCarat
        }
    }
}

/// The digits of the hero reading. The last digit is split off so the panel can dim it while the
/// reading is not stable (9.3).
public struct ScaleDigits: Sendable, Equatable {
    public var lead: String
    public var last: String
    public var unit: String
    public var text: String { lead + last }

    /// Resolution: 0.1 g under 100 g, 1 g above; ounces in hundredths; carats in tenths.
    public static func format(grams: Double, unit: ScaleUnit) -> ScaleDigits {
        var value = unit.value(fromGrams: grams)
        let digits: Int
        switch unit {
        case .grams: digits = abs(grams) < 100 ? 1 : 0
        case .ounces: digits = 2
        case .carats: digits = 1
        }
        let scale = pow(10, Double(digits))
        value = (value * scale).rounded() / scale
        if value == 0 { value = 0 }                         // no "-0.0"
        let string = String(format: "%.\(digits)f", value)
        return ScaleDigits(lead: String(string.dropLast()), last: String(string.suffix(1)), unit: unit.rawValue)
    }
}

/// Copies and log lines.
public enum ScaleText {
    /// `23.4 g`
    public static func reading(grams: Double, unit: ScaleUnit) -> String {
        let digits = ScaleDigits.format(grams: grams, unit: unit)
        return "\(digits.text) \(digits.unit)"
    }

    /// One logged reading. Persisted under `scale.history` (spec 9.5), so it is `Codable`; entries
    /// stored before `plusMinus` and `calibrated` existed still decode.
    public struct LogEntry: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var name: String
        public var grams: Double
        public var date: Date
        /// The ± estimate at the time it was logged, in grams; nil when none was shown.
        public var plusMinus: Double?
        /// Whether a calibration for the active engine was in use.
        public var calibrated: Bool

        public init(name: String, grams: Double, date: Date, plusMinus: Double? = nil, calibrated: Bool = false) {
            self.name = name
            self.grams = grams
            self.date = date
            self.plusMinus = plusMinus
            self.calibrated = calibrated
        }

        enum CodingKeys: String, CodingKey { case id, name, grams, date, plusMinus, calibrated }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            name = try c.decode(String.self, forKey: .name)
            grams = try c.decode(Double.self, forKey: .grams)
            date = try c.decode(Date.self, forKey: .date)
            plusMinus = try c.decodeIfPresent(Double.self, forKey: .plusMinus)
            calibrated = try c.decodeIfPresent(Bool.self, forKey: .calibrated) ?? false
        }
    }

    /// The logged list as CSV, in grams, with RFC 4180 quoting. `plus_minus` is empty when the
    /// entry had no estimate; `calibrated` is `yes` or `no`.
    public static func csv(_ entries: [LogEntry],
                           dateFormatter: (Date) -> String = { ISO8601DateFormatter().string(from: $0) }) -> String {
        var lines = ["name,grams,time,plus_minus,calibrated"]
        for entry in entries {
            let pm = entry.plusMinus.map { String(format: "%.1f", $0) } ?? ""
            lines.append("\(quote(entry.name)),\(String(format: "%.1f", entry.grams)),\(dateFormatter(entry.date)),\(pm),\(entry.calibrated ? "yes" : "no")")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// History footer: `n 12 · Σ 284.3 g · mean 23.7 g`.
    public struct Stats: Sendable, Equatable {
        public var count: Int
        public var sum: Double
        public var mean: Double?

        public init(_ entries: [LogEntry]) {
            count = entries.count
            sum = entries.reduce(0) { $0 + $1.grams }
            mean = entries.isEmpty ? nil : sum / Double(entries.count)
        }

        public func text(unit: ScaleUnit) -> String {
            var parts = ["n \(count)", "Σ " + ScaleText.reading(grams: sum, unit: unit)]
            if let mean { parts.append("mean " + ScaleText.reading(grams: mean, unit: unit)) }
            return parts.joined(separator: " · ")
        }
    }

    static func quote(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
