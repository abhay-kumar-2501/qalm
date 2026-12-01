import Foundation
import QalmCore

/// One row of Table mode (spec 4.15) as plain values: what the row sorts by and the masked value
/// text. The cells that move every tick (trend, min/max, age, rate) read their `MetricModel`.
struct MetricTableRow: Identifiable, Sendable, Equatable {
    let id: MetricID
    let name: String
    /// The number for sorting by value; nil for text, flags, vectors, identifying metrics and no reading.
    let value: Double?
    /// What the Value column prints: the copy text, `••••` for an identifying metric, `--` for none.
    let valueText: String
    /// The class tag: `P`, `U`, `X`, `CLI` or `Derived`.
    let source: String
    /// Seconds since the reading; nil without one.
    let age: Double?
    let state: MetricState

    /// Sort keys for `KeyPathComparator` (Optional is not Comparable). The real ordering, with
    /// missing values last in both directions, is `MetricTableContent.sorted`.
    var sortValue: Double { value ?? -.infinity }
    var sortAge: Double { age ?? .infinity }
}

enum MetricTableContent {
    /// The mask for identifying values (serials, network names, addresses), as on the tiles.
    static let mask = "••••"

    enum SortKey: Sendable, Equatable { case name, value, source, age }

    static func valueText(_ reading: MetricReading?, descriptor: MetricDescriptor) -> String {
        if descriptor.isIdentifying { return mask }
        guard let reading else { return "--" }
        return MetricPresentation.copyText(reading, descriptor: descriptor)
    }

    static func row(_ descriptor: MetricDescriptor, reading: MetricReading?, age: TimeInterval?) -> MetricTableRow {
        let number = descriptor.isIdentifying ? nil : reading?.value.number.flatMap { $0.isFinite ? $0 : nil }
        return MetricTableRow(id: descriptor.id, name: descriptor.title, value: number,
                              valueText: valueText(reading, descriptor: descriptor),
                              source: InspectorContent.classTag(descriptor.source), age: age,
                              state: MetricPresentation.state(reading, descriptor: descriptor))
    }

    /// Rows ordered by `key`. Rows without a value (or age) go last in either direction; ties keep
    /// name order, then ID order, so the order is stable from tick to tick.
    static func sorted(_ rows: [MetricTableRow], by key: SortKey, ascending: Bool) -> [MetricTableRow] {
        func byName(_ a: MetricTableRow, _ b: MetricTableRow) -> Bool {
            let c = a.name.localizedStandardCompare(b.name)
            return c == .orderedSame ? a.id.rawValue < b.id.rawValue : c == .orderedAscending
        }
        func optional(_ a: Double?, _ b: Double?, _ x: MetricTableRow, _ y: MetricTableRow) -> Bool {
            switch (a, b) {
            case let (a?, b?): return a == b ? byName(x, y) : (ascending ? a < b : a > b)
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return byName(x, y)
            }
        }
        return rows.sorted { x, y in
            switch key {
            case .name: return ascending ? byName(x, y) : byName(y, x)
            case .value: return optional(x.value, y.value, x, y)
            case .age: return optional(x.age, y.age, x, y)
            case .source:
                if x.source == y.source { return byName(x, y) }
                return ascending ? x.source < y.source : x.source > y.source
            }
        }
    }

    /// The sort key a column's comparator stands for.
    static func key(for keyPath: PartialKeyPath<MetricTableRow>) -> SortKey? {
        let keys: [(AnyKeyPath, SortKey)] = [(\MetricTableRow.name, .name), (\MetricTableRow.sortValue, .value),
                                             (\MetricTableRow.source, .source), (\MetricTableRow.sortAge, .age)]
        return keys.first { $0.0 == keyPath as AnyKeyPath }?.1
    }
}
