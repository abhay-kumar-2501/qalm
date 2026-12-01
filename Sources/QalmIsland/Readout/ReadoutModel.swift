import Foundation
import QalmCore

// Menu bar readout: model, setting keys and default fields (spec 8.1).

/// How one field is written: with a short symbol, with the descriptor's short label, or as the
/// bare value and unit.
enum ReadoutFormat: String, Codable, Sendable, CaseIterable, Equatable {
    case glyph, shortLabel, bare

    var title: String {
        switch self {
        case .glyph: "Glyph"
        case .shortLabel: "Short label"
        case .bare: "Value only"
        }
    }
}

/// One field of the readout: a metric and how to write it.
struct ReadoutField: Codable, Sendable, Equatable, Hashable {
    var metric: MetricID
    var format: ReadoutFormat
    /// Shown instead of `metric` while `battery.isCharging` is true (the default system-load
    /// field turns into `battery.power` with a bolt). Nil for fields the user picked.
    var chargingSubstitute: MetricID?

    init(metric: MetricID, format: ReadoutFormat = .bare, chargingSubstitute: MetricID? = nil) {
        self.metric = metric
        self.format = format
        self.chargingSubstitute = chargingSubstitute
    }
}

extension SettingKey where Value == Bool {
    /// `island.readout.enabled`, default on.
    static var readoutEnabled: SettingKey<Bool> { SettingKey("island.readout.enabled", default: true) }
    /// `island.readout.compact`, default on: no space between value and unit.
    static var readoutCompact: SettingKey<Bool> { SettingKey("island.readout.compact", default: true) }
    /// `island.readout.colorByState`, default on: amber or red at caution or warning.
    static var readoutColorByState: SettingKey<Bool> { SettingKey("island.readout.colorByState", default: true) }
    /// `island.readout.fullNoticeShown`, default off: the "menu bar full" notice is shown once.
    static var readoutFullNoticeShown: SettingKey<Bool> { SettingKey("island.readout.fullNoticeShown", default: false) }
}

extension SettingKey where Value == [ReadoutField] {
    /// `island.readout.fields`: the user's fields in order. Empty means "use the defaults".
    static var readoutFields: SettingKey<[ReadoutField]> { SettingKey("island.readout.fields", default: []) }
}

/// Default fields and the rules for what may be picked (pure).
enum ReadoutDefaults {
    static let maxFields = 4
    static let power: MetricID = "power.systemLoad"
    static let chargingPower: MetricID = "battery.power"
    static let isCharging: MetricID = "battery.isCharging"
    static let soc: MetricID = "thermal.soc.max"
    static let batteryPercent: MetricID = "battery.percent"
    static let cpu: MetricID = "cpu.load.total"
    static let memoryPressure: MetricID = "memory.pressure"

    /// The default three fields; with any of them missing from the catalogue (undocumented
    /// sensors off) the documented trio battery %, CPU load, memory pressure.
    static func fields(available: Set<MetricID>) -> [ReadoutField] {
        let primary: [ReadoutField] = [
            // Bare while on battery; the formatter adds the bolt when it swaps in battery.power.
            ReadoutField(metric: power, format: .bare, chargingSubstitute: chargingPower),
            ReadoutField(metric: soc, format: .bare),
            ReadoutField(metric: batteryPercent, format: .bare),
        ]
        if primary.allSatisfy({ available.contains($0.metric) }) { return primary }
        return [batteryPercent, cpu, memoryPressure]
            .filter { available.contains($0) }
            .map { ReadoutField(metric: $0, format: .bare) }
    }

    /// The fields to show: the stored list, or the defaults when it is empty. At most four.
    static func effectiveFields(stored: [ReadoutField], available: Set<MetricID>) -> [ReadoutField] {
        Array((stored.isEmpty ? fields(available: available) : stored).prefix(maxFields))
    }

    /// Whether a metric can be a readout field: a single number (or a vector, shown as its
    /// mean), not an identifying value. Without a reading yet, a unit or range says "numeric".
    static func isNumeric(_ descriptor: MetricDescriptor, latest: MetricValue?) -> Bool {
        guard !descriptor.isIdentifying else { return false }
        switch latest {
        case .number, .vector: return true
        case .text, .flag: return false
        case nil: return descriptor.unit != .none || descriptor.range != nil
        }
    }
}

/// Editing operations on the ordered field list (pure, used by the Settings view).
enum ReadoutFieldList {
    static func adding(_ metric: MetricID, to fields: [ReadoutField]) -> [ReadoutField] {
        guard fields.count < ReadoutDefaults.maxFields, !fields.contains(where: { $0.metric == metric }) else { return fields }
        return fields + [ReadoutField(metric: metric, format: .bare)]
    }

    static func removing(at index: Int, from fields: [ReadoutField]) -> [ReadoutField] {
        guard fields.indices.contains(index) else { return fields }
        var copy = fields
        copy.remove(at: index)
        return copy
    }

    /// Moves the field at `index` by `offset` places (clamped); unchanged for a bad index.
    static func moving(at index: Int, by offset: Int, in fields: [ReadoutField]) -> [ReadoutField] {
        guard fields.indices.contains(index) else { return fields }
        let target = min(max(index + offset, 0), fields.count - 1)
        guard target != index else { return fields }
        var copy = fields
        copy.insert(copy.remove(at: index), at: target)
        return copy
    }

    static func setting(_ format: ReadoutFormat, at index: Int, in fields: [ReadoutField]) -> [ReadoutField] {
        guard fields.indices.contains(index) else { return fields }
        var copy = fields
        copy[index].format = format
        return copy
    }
}
