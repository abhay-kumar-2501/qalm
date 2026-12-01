import Foundation
import QalmCore

// Menu bar readout: model, setting keys and default fields (spec 8.1).

// A field is Core's `ReadoutPin` (`island.readout.fields`, `SettingKey.readoutPinnedFields`),
// which the Telemetry inspector's "Pin to menu bar" writes too.

extension ReadoutPin.Format {
    /// The mark picker's titles (telemetry spec 8.5): the format is the cell's leading mark.
    var title: String {
        switch self {
        case .glyph: "Symbol"
        case .shortLabel: "Short label"
        case .bare: "None"
        }
    }
}

extension SettingKey where Value == Bool {
    /// `island.readout.compact`, default on: no space between value and unit.
    static var readoutCompact: SettingKey<Bool> { SettingKey("island.readout.compact", default: true) }
    /// `island.readout.colorByState`, default on: amber or red at caution or warning.
    static var readoutColorByState: SettingKey<Bool> { SettingKey("island.readout.colorByState", default: true) }
    /// `island.readout.fullNoticeShown`, default off: the "menu bar full" notice is shown once.
    static var readoutFullNoticeShown: SettingKey<Bool> { SettingKey("island.readout.fullNoticeShown", default: false) }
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
    static func fields(available: Set<MetricID>) -> [ReadoutPin] {
        let primary: [ReadoutPin] = [
            // Bare while on battery; the formatter adds the bolt when it swaps in battery.power.
            ReadoutPin(metric: power, format: .bare, chargingSubstitute: chargingPower),
            ReadoutPin(metric: soc, format: .bare),
            ReadoutPin(metric: batteryPercent, format: .bare),
        ]
        if primary.allSatisfy({ available.contains($0.metric) }) { return primary }
        return [batteryPercent, cpu, memoryPressure]
            .filter { available.contains($0) }
            .map { ReadoutPin(metric: $0, format: .bare) }
    }

    /// The fields to show: the stored list, or the defaults when it is empty. At most four.
    static func effectiveFields(stored: [ReadoutPin], available: Set<MetricID>) -> [ReadoutPin] {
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
    static func adding(_ metric: MetricID, to fields: [ReadoutPin]) -> [ReadoutPin] {
        guard fields.count < ReadoutDefaults.maxFields, !fields.contains(where: { $0.metric == metric }) else { return fields }
        return fields + [ReadoutPin(metric: metric, format: .bare)]
    }

    static func removing(at index: Int, from fields: [ReadoutPin]) -> [ReadoutPin] {
        guard fields.indices.contains(index) else { return fields }
        var copy = fields
        copy.remove(at: index)
        return copy
    }

    /// Moves the field at `index` by `offset` places (clamped); unchanged for a bad index.
    static func moving(at index: Int, by offset: Int, in fields: [ReadoutPin]) -> [ReadoutPin] {
        guard fields.indices.contains(index) else { return fields }
        let target = min(max(index + offset, 0), fields.count - 1)
        guard target != index else { return fields }
        var copy = fields
        copy.insert(copy.remove(at: index), at: target)
        return copy
    }

    /// Drag-to-reorder: the fields at `source` moved before `destination` (an index in the
    /// original list), like `MutableCollection.move(fromOffsets:toOffset:)`.
    static func moving(fromOffsets source: IndexSet, toOffset destination: Int, in fields: [ReadoutPin]) -> [ReadoutPin] {
        let valid = source.filter { fields.indices.contains($0) }
        guard !valid.isEmpty else { return fields }
        let moved = valid.map { fields[$0] }
        var rest: [ReadoutPin] = []
        var insertAt = 0
        for (index, field) in fields.enumerated() {
            if index == destination { insertAt = rest.count }
            if !valid.contains(index) { rest.append(field) }
        }
        if destination >= fields.count { insertAt = rest.count }
        rest.insert(contentsOf: moved, at: min(insertAt, rest.count))
        return rest
    }

    static func setting(_ format: ReadoutPin.Format, at index: Int, in fields: [ReadoutPin]) -> [ReadoutPin] {
        guard fields.indices.contains(index) else { return fields }
        var copy = fields
        copy[index].format = format
        return copy
    }
}
