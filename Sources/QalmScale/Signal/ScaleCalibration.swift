import Foundation
import QalmCore

/// A reference mass for calibration. Only masses fixed by law or by a published specification,
/// and heavy ones, because the gain error is roughly the finger's wobble divided by the mass.
public struct ScaleReference: Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    /// nil for Custom: the user types the grams.
    public var grams: Double?
    public var id: String { name }

    public static let custom = ScaleReference(name: "Custom", grams: nil)
    public static let all: [ScaleReference] = [
        ScaleReference(name: "10 US nickels", grams: 50.0),
        ScaleReference(name: "8 US quarters", grams: 45.36),
        ScaleReference(name: "5 × €2 coins", grams: 42.5),
        ScaleReference(name: "5 × €1 coins", grams: 37.5),
        ScaleReference(name: "2 AA alkaline batteries", grams: 46),
        custom,
    ]
    /// A custom reference must be at least this heavy (lighter ones give a poor gain).
    public static let minimumCustom = 20.0
    public static let maximumCustom = 400.0

    /// Grams typed for Custom, or nil when it is not a number in range.
    public static func customGrams(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "g", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let grams = Double(cleaned), grams >= minimumCustom, grams <= maximumCustom else { return nil }
        return grams
    }
}

/// The two-placement maths (spec 9.5): one gain, no offset (the reading is differential).
public enum ScaleCalibrationMath {
    public enum Outcome: Sendable, Equatable {
        case accepted(gain: Double)
        /// A step under 10 raw: too light, or the item never reached the pad.
        case tooSmall
        /// The two steps differ by more than 15 %.
        case inconsistent
        /// The gain is outside 0.5…2.0: the wrong reference, or something else on the pad.
        case outOfRange
    }

    public static let minimumStep = 10.0
    public static let maximumSpread = 0.15
    public static let gainRange = 0.5...2.0

    public static func solve(mass: Double, first: Double, second: Double) -> Outcome {
        guard first >= minimumStep, second >= minimumStep else { return .tooSmall }
        guard abs(first - second) / max(first, second) <= maximumSpread else { return .inconsistent }
        let gain = mass / ((first + second) / 2)
        guard gainRange.contains(gain) else { return .outOfRange }
        return .accepted(gain: gain)
    }
}

/// A saved calibration for one Mac.
public struct CalibrationRecord: Codable, Sendable, Equatable {
    public var gain: Double
    public var reference: String
    public var date: Date

    public init(gain: Double, reference: String, date: Date) {
        self.gain = gain
        self.reference = reference
        self.date = date
    }

    /// A finite gain inside `ScaleCalibrationMath.gainRange`; anything else counts as not calibrated.
    public var isUsable: Bool { gain.isFinite && ScaleCalibrationMath.gainRange.contains(gain) }
}

/// The calibrations by device key, stored as a plain JSON object. Decoded entry by entry, so one
/// unreadable record is dropped without losing the others.
struct CalibrationTable: Codable, Sendable, Equatable, ExpressibleByDictionaryLiteral {
    var records: [String: CalibrationRecord]

    init(_ records: [String: CalibrationRecord] = [:]) { self.records = records }
    init(dictionaryLiteral elements: (String, CalibrationRecord)...) {
        records = Dictionary(elements, uniquingKeysWith: { _, last in last })
    }

    subscript(key: String) -> CalibrationRecord? {
        get { records[key] }
        set { records[key] = newValue }
    }

    var isEmpty: Bool { records.isEmpty }

    private struct Lenient: Decodable {
        let record: CalibrationRecord?
        init(from decoder: any Decoder) throws { record = try? CalibrationRecord(from: decoder) }
    }

    init(from decoder: any Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([String: Lenient].self)
        records = entries.compactMapValues(\.record)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(records)
    }
}

enum ScaleSettings {
    /// Calibrations by device key (`"<deviceFamilyID or -1>-<hw.model>"`).
    static let calibrations = SettingKey<CalibrationTable>("scale.calibration.v2", default: [:])
    static let unit = SettingKey<ScaleUnit>("scale.unit", default: .grams)

    /// Keys of the pre-rebuild scale: its calibration, its raw ceiling and its history of up to
    /// 200 typed item names.
    static let retiredKeys = ["scale.calibration", "scale.maxRaw", "scale.history"]

    /// Removes `retiredKeys`. Safe on every start: it does nothing once they are gone. Only the
    /// real store can remove a key; other `SettingsStoring`s (test fakes) have nothing to clean.
    @MainActor static func removeRetiredKeys(from settings: any SettingsStoring) {
        guard let store = settings as? SettingsStore else { return }
        for name in retiredKeys { store.reset(SettingKey<Bool>(name, default: false)) }
    }
}

/// Reads and writes the calibration of this Mac's trackpad.
@MainActor struct CalibrationStore {
    let settings: any SettingsStoring
    let force: any TrackpadForceProviding
    /// `hw.model`, injectable for tests.
    let model: String

    static func key(familyID: Int?, model: String) -> String { "\(familyID ?? -1)-\(model)" }

    /// The usable records. Records with an unusable gain are dropped from the store here.
    private var table: CalibrationTable {
        let stored = settings.get(ScaleSettings.calibrations)
        let usable = CalibrationTable(stored.records.filter { $0.value.isUsable })
        if usable != stored { settings.set(ScaleSettings.calibrations, usable) }
        return usable
    }

    /// This Mac's record. Before the force device has been resolved (no family ID yet), any
    /// record for this model counts.
    var record: CalibrationRecord? {
        let all = table.records
        if let familyID = force.deviceFamilyID { return all[Self.key(familyID: familyID, model: model)] }
        return all.first { $0.key.hasSuffix("-\(model)") }?.value
    }

    func save(_ record: CalibrationRecord) {
        guard record.isUsable else { return }
        var all = table
        all[Self.key(familyID: force.deviceFamilyID, model: model)] = record
        settings.set(ScaleSettings.calibrations, all)
    }

    func reset() {
        var all = table
        if let familyID = force.deviceFamilyID {
            all[Self.key(familyID: familyID, model: model)] = nil
        } else {
            all.records = all.records.filter { !$0.key.hasSuffix("-\(model)") }
        }
        settings.set(ScaleSettings.calibrations, all)
    }

    /// `hw.model`, for example `Mac16,12`.
    nonisolated static func hardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// The calibration sheet's state: pick a reference, then weigh it twice (a lift between).
public struct CalibrationFlow: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case pick
        /// `steps` holds the locked raw steps captured so far (0, 1 or 2).
        case weigh(steps: [Double])
        case result(ScaleCalibrationMath.Outcome)
    }

    public var step: Step = .pick
    public var reference: ScaleReference = ScaleReference.all[0]
    public var customText = ""
    /// False after a capture until the item is lifted off (the engine returns to Ready or the
    /// finger lifts), so one placement is never counted twice.
    private var armed = true

    public init() {}

    /// The reference's grams, or nil when Custom holds no valid number.
    public var mass: Double? { reference.grams ?? ScaleReference.customGrams(customText) }

    public var canStart: Bool { mass != nil }

    public mutating func start() {
        guard canStart else { return }
        step = .weigh(steps: [])
        armed = true
    }

    /// The engine locked with this raw step.
    public mutating func captured(rawStep: Double) {
        guard case .weigh(var steps) = step, armed, let mass else { return }
        steps.append(rawStep)
        armed = false
        if steps.count == 2 {
            step = .result(ScaleCalibrationMath.solve(mass: mass, first: steps[0], second: steps[1]))
        } else {
            step = .weigh(steps: steps)
        }
    }

    /// The item came off (Ready, or the finger lifted): the next lock is a new placement.
    public mutating func itemRemoved() { armed = true }
}
