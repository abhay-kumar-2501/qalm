import Foundation
import QalmCore
@testable import QalmIsland

/// A descriptor with history, for the cell styles that need it.
func cellDescriptor(_ id: String, unit: MetricUnit, title: String? = nil, short: String = "TEST",
                    range: ClosedRange<Double>? = nil, fraction: Int = 0, keepsHistory: Bool = true,
                    warnAbove: Double? = nil, criticalAbove: Double? = nil,
                    warnBelow: Double? = nil, criticalBelow: Double? = nil) -> MetricDescriptor {
    MetricDescriptor(id: MetricID(id), category: .system, title: title ?? id, shortLabel: short, unit: unit,
                     source: .publicAPI("test"), maxDemand: .ambient, range: range,
                     warnAbove: warnAbove, criticalAbove: criticalAbove, warnBelow: warnBelow, criticalBelow: criticalBelow,
                     fractionDigits: fraction, keepsHistory: keepsHistory)
}

/// The default descriptors plus the metrics the other styles draw: a pair, a vector, the core map.
func cellCatalog() -> [MetricDescriptor] {
    var list = Array(defaultDescriptors().values).map { d in
        // The defaults with history, as the live hub has them.
        cellDescriptor(d.id.rawValue, unit: d.unit, title: d.title, short: d.shortLabel, range: d.range,
                       fraction: d.fractionDigits, warnAbove: d.warnAbove, criticalAbove: d.criticalAbove,
                       warnBelow: d.warnBelow, criticalBelow: d.criticalBelow)
    }
    list += [
        cellDescriptor("network.down", unit: .bytesPerSecond, title: "Download", short: "DOWN"),
        cellDescriptor("network.up", unit: .bytesPerSecond, title: "Upload", short: "UP"),
        cellDescriptor("cpu.load.perCore", unit: .percent, title: "Per-core load", short: "CORE", range: 0...100, keepsHistory: false),
        cellDescriptor("cpu.coreMap", unit: .none, title: "Core map", short: "CMAP", keepsHistory: false),
        cellDescriptor("power.systemIn", unit: .watts, title: "Power from adapter", short: "IN W", range: 0...140, fraction: 1),
    ]
    return list
}

/// The cells for fields and values through the real gatherer, on a fake hub.
@MainActor func cells(hub: FakeSensorHub, fields: [ReadoutPin], styles: [String: String], colour: Bool = false,
                      compact: Bool = true, level: ReadoutLadder.Level = .full, now: Date = Date()) -> [ReadoutCellSpec] {
    ReadoutCellSource.cells(hub: hub, fields: fields, styles: styles, compact: compact, colorByState: colour,
                            level: level, now: now)
}
