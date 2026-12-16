import Foundation
import QalmCore

/// An item of known mass for calibration. Only masses fixed by law or by a published
/// specification (coins), and the AA battery, which is marked approximate.
public struct CalibrationCoin: Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    /// Grams each; nil for Custom: the user types it.
    public var grams: Double?
    public var approximate = false
    /// "coins", "batteries": what the steps count.
    public var plural = "coins"
    public var id: String { name }

    public static let usNickel = CalibrationCoin(name: "US nickel", grams: 5.000)
    public static let custom = CalibrationCoin(name: "Other", grams: nil, plural: "items")
    public static let all: [CalibrationCoin] = [
        usNickel,
        CalibrationCoin(name: "US quarter", grams: 5.670),
        CalibrationCoin(name: "€2 coin", grams: 8.50),
        CalibrationCoin(name: "€1 coin", grams: 7.50),
        CalibrationCoin(name: "UK £1 coin", grams: 8.75),
        CalibrationCoin(name: "AA battery", grams: 23, approximate: true, plural: "batteries"),
        custom,
    ]
    /// A custom item weighs between these (grams each).
    public static let minimumCustom = 1.0
    public static let maximumCustom = 100.0

    /// Grams typed for Other, or nil when it is not a number in range.
    public static func customGrams(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "g", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let grams = Double(cleaned), grams >= minimumCustom, grams <= maximumCustom else { return nil }
        return grams
    }

    /// The label in the picker: "US nickel · 5.000 g", "AA battery · ≈ 23 g".
    public var label: String {
        guard let grams else { return name }
        let text = grams == grams.rounded() && approximate ? "\(Int(grams))" : String(format: "%.3f", grams)
        return "\(name) · \(approximate ? "≈ " : "")\(text) g"
    }
}

/// What a calibration attempt came to (spec 9.5).
public enum CalibrationFailure: Sendable, Equatable {
    /// A capture never got steady.
    case unsteady
    /// The pad barely moved: too few coins, or they never reached it.
    case barelyNoticed
    /// The second step did not add what the first did. `read`: what the first step's gain makes of it.
    case notLinear(read: Double, expected: Double)
    /// After the coins came off the reading did not return to zero: the finger changed.
    case fingerChanged
    /// A gain outside 0.4…2.5: the wrong coin or count.
    case farOff
    /// The pad still saw a second contact when the step gave up: the coins touch it.
    case extraContact

    public var message: String {
        switch self {
        case .unsteady: "Couldn't get a steady reading. Rest your wrist and touch lightly."
        case .barelyNoticed: "The trackpad barely noticed the coins. Use more coins."
        case .notLinear(let read, let expected):
            "The second step read \(Int(read.rounded())) g, expected about \(Int(expected.rounded())) g. Keep your finger pressure the same and try again."
        case .fingerChanged: "Your finger pressure changed during calibration. Rest your wrist and try again."
        case .farOff: "Readings are far from the coin weight. Check the coin type and count."
        case .extraContact: "The trackpad took the coins for a finger. Put them in a paper cup and try again."
        }
    }
}

/// The calibration maths (spec 9.5): two loads of the same coin on one resting finger, then the
/// coins off again, become a piecewise-linear `ScaleModel` or one specific reason why not.
public enum ScaleCalibrationMath {
    public enum Outcome: Sendable, Equatable {
        case accepted(points: [CalibrationPoint])
        case failed(CalibrationFailure)
    }

    /// Each point's grams per raw unit must be in here.
    public static let gainRange = 0.4...2.5
    /// The second step must differ from the first by at least this much raw.
    public static let minimumSeparation = 8.0
    /// The second step's slope over the first's.
    public static let linearityRange = 0.67...1.5
    /// The heaviest load must be at least this many grams.
    public static let minimumTop = 20.0
    /// After the coins come off, |raw| must be within `max(returnBandMin, returnBandFraction × r2)`.
    public static let returnBandMin = 4.0
    public static let returnBandFraction = 0.06

    /// The raw band around zero that counts as "back to zero" after a step 2 of `second`.
    public static func returnBand(_ second: Double) -> Double { max(returnBandMin, returnBandFraction * second) }

    /// `m1`, `m2`: the masses of step 1 and 2; `r1`, `r2`: the raw steps they produced; `back`:
    /// the raw step after the coins were taken out again.
    public static func evaluate(m1: Double, m2: Double, r1: Double, r2: Double, back: Double) -> Outcome {
        guard r1 > 0, r2 > 0 else { return .failed(.barelyNoticed) }
        guard gainRange.contains(m1 / r1), gainRange.contains(m2 / r2) else { return .failed(.farOff) }
        let s1 = m1 / r1
        guard r2 > r1 else { return .failed(.notLinear(read: r2 * s1, expected: m2)) }
        guard r2 - r1 >= minimumSeparation else { return .failed(.barelyNoticed) }
        let s2 = (m2 - m1) / (r2 - r1)
        guard linearityRange.contains(s2 / s1) else { return .failed(.notLinear(read: r2 * s1, expected: m2)) }
        guard m2 >= minimumTop else { return .failed(.barelyNoticed) }
        guard abs(back) <= returnBand(r2) else { return .failed(.fingerChanged) }
        return .accepted(points: [CalibrationPoint(raw: r1, grams: m1), CalibrationPoint(raw: r2, grams: m2)])
    }

    /// True when a stored point list is a usable model: 1…4 points, increasing in raw and grams,
    /// each gain inside `gainRange`.
    static func isUsable(_ points: [CalibrationPoint]) -> Bool {
        guard (1...4).contains(points.count) else { return false }
        var previous = CalibrationPoint(raw: 0, grams: 0)
        for point in points {
            guard point.raw.isFinite, point.grams.isFinite, point.raw > previous.raw, point.grams > previous.grams,
                  gainRange.contains(point.grams / point.raw) else { return false }
            previous = point
        }
        return true
    }
}

/// A saved calibration for one Mac (`scale.calibration.v3`).
public struct CalibrationRecord: Codable, Sendable, Equatable {
    public static let version = 3

    public var version: Int
    public var points: [CalibrationPoint]
    /// "US nickel", "2.5 g item" for Other, or "10 US nickels" for a migrated v2 record.
    public var item: String
    /// Grams of one item (the step's mass for a migrated record).
    public var itemGrams: Double
    /// Items per step (1 for a migrated record).
    public var perStep: Int
    public var date: Date
    /// Grams above which there is no number; nil means 1.5 × the heaviest point, at least 300 g.
    public var limit: Double?

    private enum CodingKeys: String, CodingKey {
        case version = "v", points, item, itemGrams, perStep, date, limit
    }

    public init(points: [CalibrationPoint], item: String, itemGrams: Double, perStep: Int, date: Date, limit: Double? = nil) {
        self.version = Self.version
        self.points = points
        self.item = item
        self.itemGrams = itemGrams
        self.perStep = perStep
        self.date = date
        self.limit = limit
    }

    /// A v2 record (one gain) as a single point at 50 g with the uncalibrated 300 g cap.
    init(migrating legacy: LegacyCalibration) {
        self.init(points: [CalibrationPoint(raw: 50 / legacy.gain, grams: 50)], item: legacy.reference, itemGrams: 50,
                  perStep: 1, date: legacy.date, limit: ScaleModel.defaultLimit)
    }

    public var model: ScaleModel { ScaleModel(points: points, limit: limit) }

    /// How far it weighs: "up to" this many grams.
    public var rangeLimit: Double { model.shownLimit }

    /// A usable version, points and limit; anything else counts as not calibrated.
    public var isUsable: Bool {
        guard version == Self.version, ScaleCalibrationMath.isUsable(points), let top = points.last else { return false }
        if let limit { return limit.isFinite && limit >= top.grams }
        return true
    }
}

/// The v2 record: one gain. Read only, to migrate it.
struct LegacyCalibration: Codable, Sendable, Equatable {
    var gain: Double
    var reference: String
    var date: Date

    var isUsable: Bool { gain.isFinite && (0.5...2.0).contains(gain) }
}

/// A record type whose newer versions this code must keep untouched.
protocol VersionedRecord: Codable, Sendable, Equatable {
    /// The version this code writes and understands; nil when the record has no version.
    static var currentVersion: Int? { get }
}

/// Any JSON value, to carry an entry of a newer version through a rewrite unread.
enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var version: Int? {
        // Any number can sit in a file: `Int(1e20)` or `Int(.nan)` would trap.
        guard case .object(let fields) = self, case .number(let v)? = fields["v"], v.isFinite else { return nil }
        return Int(exactly: v.rounded(.towardZero))
    }
}

/// Records by device key, stored as a plain JSON object. Decoded entry by entry, so one
/// unreadable record is dropped without losing the others. An entry that does not decode but
/// carries a newer `v` than `Record.currentVersion` is kept as it is (`opaque`), so an older
/// build never deletes what a newer one wrote.
struct RecordTable<Record: VersionedRecord>: Codable, Sendable, Equatable, ExpressibleByDictionaryLiteral {
    var records: [String: Record]
    var opaque: [String: JSONValue] = [:]

    init(_ records: [String: Record] = [:]) { self.records = records }
    init(dictionaryLiteral elements: (String, Record)...) {
        records = Dictionary(elements, uniquingKeysWith: { _, last in last })
    }

    subscript(key: String) -> Record? {
        get { records[key] }
        set { records[key] = newValue }
    }

    var isEmpty: Bool { records.isEmpty && opaque.isEmpty }

    private struct Lenient: Decodable {
        let record: Record?
        let raw: JSONValue?
        init(from decoder: any Decoder) throws {
            record = try? Record(from: decoder)
            raw = try? JSONValue(from: decoder)
        }
    }

    init(from decoder: any Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([String: Lenient].self)
        records = entries.compactMapValues(\.record)
        for (key, entry) in entries where entry.record == nil {
            if let raw = entry.raw, let current = Record.currentVersion, let version = raw.version, version > current {
                opaque[key] = raw
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        var merged = opaque.mapValues { $0 as any Encodable }
        for (key, record) in records { merged[key] = record }
        try container.encode(merged.mapValues { AnyEncodable($0) })
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
}

extension CalibrationRecord: VersionedRecord { static var currentVersion: Int? { version } }
extension LegacyCalibration: VersionedRecord { static var currentVersion: Int? { nil } }

typealias CalibrationTable = RecordTable<CalibrationRecord>
typealias LegacyCalibrationTable = RecordTable<LegacyCalibration>

enum ScaleSettings {
    /// Calibrations by device key (`"<deviceFamilyID or -1>-<hw.model>"`).
    static let calibrations = SettingKey<CalibrationTable>("scale.calibration.v3", default: [:])
    /// The one-gain records of the previous version, migrated on first read and then emptied.
    static let legacyCalibrations = SettingKey<LegacyCalibrationTable>("scale.calibration.v2", default: [:])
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

/// Reads and writes the calibration of this Mac's trackpad. Reading never writes: cleaning up
/// and migrating v2 happen once, in `cleanUp()` (session start, save, reset).
@MainActor struct CalibrationStore {
    let settings: any SettingsStoring
    let force: any TrackpadForceProviding
    /// `hw.model`, injectable for tests.
    let model: String

    static func key(familyID: Int?, model: String) -> String { "\(familyID ?? -1)-\(model)" }

    /// The usable records, with v2 gains that have not been moved yet read as migrated ones.
    private var usable: [String: CalibrationRecord] {
        var result = settings.get(ScaleSettings.calibrations).records.filter { $0.value.isUsable }
        for (key, old) in settings.get(ScaleSettings.legacyCalibrations).records where old.isUsable && result[key] == nil {
            result[key] = CalibrationRecord(migrating: old)
        }
        return result
    }

    /// Drops records this code cannot use (never one of a newer version), moves v2 gains over as v3
    /// records (once: the v2 table is emptied) and writes only if something changed.
    func cleanUp() {
        let stored = settings.get(ScaleSettings.calibrations)
        var cleaned = stored
        cleaned.records = stored.records.filter { $0.value.isUsable || $0.value.version > CalibrationRecord.version }
        let legacy = settings.get(ScaleSettings.legacyCalibrations)
        for (key, old) in legacy.records where old.isUsable && cleaned.records[key] == nil && cleaned.opaque[key] == nil {
            cleaned.records[key] = CalibrationRecord(migrating: old)
        }
        if !legacy.isEmpty { settings.set(ScaleSettings.legacyCalibrations, [:]) }
        if cleaned != stored { settings.set(ScaleSettings.calibrations, cleaned) }
    }

    /// This Mac's record. A record saved before the device was resolved (`-1-<model>`) counts once
    /// it is. Before the device is resolved, the newest record for this model counts.
    var record: CalibrationRecord? { current?.record }

    /// `record` and the key it is stored under.
    private var current: (key: String, record: CalibrationRecord)? {
        let all = usable
        if let familyID = force.deviceFamilyID {
            for key in [Self.key(familyID: familyID, model: model), Self.key(familyID: nil, model: model)] {
                if let record = all[key] { return (key, record) }
            }
            return nil
        }
        guard let newest = all.filter({ $0.key.hasSuffix("-\(model)") }).max(by: { $0.value.date < $1.value.date }) else { return nil }
        return (newest.key, newest.value)
    }

    func save(_ record: CalibrationRecord) {
        guard record.isUsable else { return }
        cleanUp()
        var all = settings.get(ScaleSettings.calibrations)
        all[Self.key(familyID: force.deviceFamilyID, model: model)] = record
        if force.deviceFamilyID != nil { all[Self.key(familyID: nil, model: model)] = nil }   // the early save is replaced
        settings.set(ScaleSettings.calibrations, all)
    }

    /// Removes this Mac's record, whichever key it was saved under. Before the device is resolved
    /// only the record shown goes: another trackpad on this Mac keeps its own calibration.
    func reset() {
        cleanUp()
        var all = settings.get(ScaleSettings.calibrations)
        if let familyID = force.deviceFamilyID {
            all[Self.key(familyID: familyID, model: model)] = nil
            all[Self.key(familyID: nil, model: model)] = nil
        } else if let key = current?.key {
            all[key] = nil
        } else {
            return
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

/// The calibration screens' state: set up, then four captures on one resting finger (zero, N
/// coins, 2N coins, back to zero), then the result. The session feeds it what the engine does.
///
/// A capture is a lock that is still locked `captureHold` later. Locks that cannot be the step
/// asked for (a gain outside range, or a second step not 8 above the first) are ignored: the
/// flow keeps waiting rather than failing on a half-poured load.
public struct CalibrationFlow: Sendable, Equatable {
    public enum Stage: Int, Sendable, Equatable { case zero, first, second, back }

    public enum Step: Sendable, Equatable {
        case setup
        case running(Stage)
        case result(ScaleCalibrationMath.Outcome)
    }

    public static let perStepRange = 3...20
    /// A step aims at about this many grams.
    public static let targetStepGrams = 50.0
    /// Step 2 may weigh at most this much in total (the pad's useful range).
    public static let maximumTotalGrams = 250.0
    /// A lock counts as a capture only once it has lasted this long.
    public static let captureHold: TimeInterval = 1.0
    /// The finger's Ready must last this long before the zero counts.
    public static let zeroHold: TimeInterval = 1.0
    /// No capture this long into step 1 or 2: the pad never noticed the coins.
    public static let stepTimeout: TimeInterval = 25
    /// Coins out but the reading never back to zero this long: the finger changed.
    public static let returnTimeout: TimeInterval = 10

    public var step: Step = .setup
    public var coin: CalibrationCoin = .usNickel {
        didSet { if coin != oldValue { perStep = defaultPerStep } }
    }
    public var customText = "" {
        didSet { if customText != oldValue { perStep = defaultPerStep } }
    }
    public var perStep = 10 {
        didSet { perStep = min(max(perStep, Self.perStepRange.lowerBound), Self.perStepRange.upperBound) }
    }
    /// The raw steps captured so far, and the check after the coins came off.
    public private(set) var firstRaw: Double?
    public private(set) var secondRaw: Double?
    public private(set) var backRaw: Double?
    /// Set when the flow went back to the start: "Your finger lifted. Starting over."
    public private(set) var restartNote: String?

    public static let restartedNote = "Your finger lifted. Starting over."

    public init() {}

    /// Grams of one item, or nil when Other holds no valid number.
    public var coinGrams: Double? { coin.grams ?? CalibrationCoin.customGrams(customText) }
    /// About 50 g per step, 3 to 20 items (for Other: from the grams typed, else 10).
    public var defaultPerStep: Int {
        guard let grams = coinGrams else { return 10 }
        return min(max(Int((Self.targetStepGrams / grams).rounded(.up)), Self.perStepRange.lowerBound), Self.perStepRange.upperBound)
    }
    public var firstMass: Double? { coinGrams.map { $0 * Double(perStep) } }
    public var secondMass: Double? { firstMass.map { $0 * 2 } }
    /// True when the total of step 2 is more than the pad weighs well.
    public var tooHeavy: Bool { (secondMass ?? 0) > Self.maximumTotalGrams }
    public var canStart: Bool { firstMass != nil && !tooHeavy }

    public var stage: Stage? {
        if case .running(let stage) = step { stage } else { nil }
    }

    public mutating func start() {
        guard canStart else { return }
        clearCaptures()
        restartNote = nil
        step = .running(.zero)
    }

    /// Back to the set-up screen (Recalibrate), keeping the coin and count.
    public mutating func backToSetup() {
        clearCaptures()
        restartNote = nil
        step = .setup
    }

    /// The finger lifted (or was replaced) mid-way: back to the zero, nothing kept.
    public mutating func restart() {
        guard let stage else { return }
        clearCaptures()
        step = .running(.zero)
        if stage != .zero { restartNote = Self.restartedNote }
    }

    /// The engine took the zero and held it for `zeroHold`.
    public mutating func zeroSet() {
        guard stage == .zero else { return }
        restartNote = nil
        step = .running(.first)
    }

    /// A lock that has lasted `captureHold` with this raw step. Locks that cannot be the step
    /// asked for are ignored (keep waiting): a gain outside range, or a second step under 8 above
    /// the first. After step 2, only a step within the return band counts as the return to zero.
    public mutating func captured(rawStep: Double) {
        switch stage {
        case .first:
            guard let mass = firstMass, rawStep > 0, ScaleCalibrationMath.gainRange.contains(mass / rawStep) else { return }
            firstRaw = rawStep
            step = .running(.second)
        case .second:
            guard let first = firstRaw, let mass = secondMass, rawStep > 0,
                  ScaleCalibrationMath.gainRange.contains(mass / rawStep),
                  rawStep >= first + ScaleCalibrationMath.minimumSeparation else { return }
            secondRaw = rawStep
            step = .running(.back)
        case .back:
            returned(rawStep: rawStep)
        default:
            break
        }
    }

    /// The raw step with the coins out and the finger steady. Counts only inside the return band;
    /// otherwise the flow keeps waiting (the cup may still hold a coin).
    public mutating func returned(rawStep: Double) {
        guard stage == .back, let first = firstRaw, let second = secondRaw, let m1 = firstMass, let m2 = secondMass,
              abs(rawStep) <= ScaleCalibrationMath.returnBand(second) else { return }
        backRaw = rawStep
        step = .result(ScaleCalibrationMath.evaluate(m1: m1, m2: m2, r1: first, r2: second, back: rawStep))
    }

    /// A capture never got steady.
    public mutating func unsteady() {
        guard let stage, stage != .zero else { return }
        step = .result(.failed(.unsteady))
    }

    /// Gave up waiting (the session's timeouts): `.first`/`.second` → barely noticed, or the coins
    /// touch the pad when a second contact is still there (`extraContact`); `.back` → finger changed.
    public mutating func timedOut(extraContact: Bool = false) {
        switch stage {
        case .first, .second: step = .result(.failed(extraContact ? .extraContact : .barelyNoticed))
        case .back: step = .result(.failed(.fingerChanged))
        default: break
        }
    }

    /// The record an accepted result saves.
    public func record(date: Date) -> CalibrationRecord? {
        guard case .result(.accepted(let points)) = step, let grams = coinGrams else { return nil }
        return CalibrationRecord(points: points, item: itemName(grams: grams), itemGrams: grams, perStep: perStep, date: date)
    }

    /// The coin's name, or "2.5 g item" for Other (its name, "Other", says nothing later).
    func itemName(grams: Double) -> String {
        guard coin == .custom else { return coin.name }
        // As stored, to 2 decimals with trailing zeros trimmed: 2.25, not 2.2; 6, not 6.00.
        var text = String(format: "%.2f", grams)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return "\(text) g item"
    }

    private mutating func clearCaptures() {
        firstRaw = nil
        secondRaw = nil
        backRaw = nil
    }
}
