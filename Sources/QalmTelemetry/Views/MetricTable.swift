import QalmCore
import SwiftUI

/// Table mode (spec 4.15): the page's metrics (or the filter's matches) as one sortable table.
/// It lists exactly what the page subscribes to, so it adds no demand. The selection is the
/// dashboard's, so the inspector and ⌘C follow the selected row.
struct MetricTable: View {
    @Bindable var model: TelemetryModel
    @State private var sortOrder: [KeyPathComparator<MetricTableRow>] = []

    var body: some View {
        let rows = sortedRows
        Group {
            if rows.isEmpty {
                ContentUnavailableView("No metrics", systemImage: "tablecells",
                                       description: Text(model.isFiltering ? "Nothing matches the filter." : "This page has nothing to show on this Mac."))
            } else {
                table(rows)
            }
        }
        .accessibilityLabel("\(model.page.title) metrics table")
    }

    private var sortedRows: [MetricTableRow] {
        let rows = model.reticleIDs.compactMap { id -> MetricTableRow? in
            guard let m = model.sampler.model(for: id) else { return nil }
            return MetricTableContent.row(m.descriptor, reading: m.reading, age: model.age(of: m))
        }
        guard let first = sortOrder.first, let key = MetricTableContent.key(for: first.keyPath) else { return rows }
        return MetricTableContent.sorted(rows, by: key, ascending: first.order == .forward)
    }

    private func table(_ rows: [MetricTableRow]) -> some View {
        Table(rows, selection: Binding(get: { model.selection }, set: { model.select($0) }), sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 4) {
                    if row.state != .normal {
                        Image(systemName: row.state.symbolName).foregroundStyle(row.state.color)
                            .accessibilityLabel(row.state.title)
                    }
                    Text(row.name).lineLimit(1)
                }
            }
            .width(min: 160, ideal: 180)
            TableColumn("Value", value: \.sortValue) { row in
                Text(row.valueText).monospacedDigit().lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel(row.valueText == MetricTableContent.mask ? "Hidden" : row.valueText)
            }
            .width(96)
            TableColumn("Trend") { row in
                MetricCell(model: model, id: row.id) { m in
                    if m.hasTrend { TableTrend(samples: m.samples) } else { Color.clear }
                }
            }
            .width(72)
            TableColumn("Min / Max") { row in
                MetricCell(model: model, id: row.id) { m in
                    Text(minMax(m)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(96)
            TableColumn("Source", value: \.source) { row in
                TagLabel(row.source, tint: row.source == "U" || row.source == "X" ? .muted : .primary)
            }
            .width(52)
            TableColumn("Rate") { row in
                MetricCell(model: model, id: row.id) { m in
                    Text(model.rateLabel(for: m)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(60)
            TableColumn("Age", value: \.sortAge) { row in
                Text(row.age.map(MetricPresentation.ageLabel) ?? "--")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .width(52)
            TableColumn("ID") { row in
                Text(row.id.rawValue).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    .textSelection(.enabled)
            }
            .width(170)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: MetricID.self) { ids in
            if let id = ids.first { menu(for: id) }
        } primaryAction: { ids in
            if let id = ids.first { model.select(id); model.focusInspector() }
        }
    }

    @ViewBuilder private func menu(for id: MetricID) -> some View {
        Button("Copy value") { model.select(id); model.copyFocusedValue() }
        Button("Copy JSON") { model.select(id); model.copyFocusedJSON() }
        if let d = model.hub.descriptor(id), TelemetryPins.canPin(d, latest: model.hub.latest(id)) {
            Divider()
            Button("Pin to menu bar") { model.select(id); model.toggleReadoutPin() }
            Button("Pin to Island") { model.select(id); model.toggleIslandPin() }
        }
        Divider()
        Button("Show in instruments") { model.showInInstruments(id) }
    }

    private func minMax(_ m: MetricModel) -> String {
        guard m.hasTrend, let stats = m.stats else { return "" }
        let d = m.descriptor
        func f(_ v: Double) -> String { TelemetryFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits, signed: MetricPresentation.isSigned(d)) }
        return "\(f(stats.min)) – \(f(stats.max))"
    }
}

/// A cell drawn from its metric's live model (history, statistics, rate) rather than the row's
/// plain values.
private struct MetricCell<Content: View>: View {
    let model: TelemetryModel
    let id: MetricID
    @ViewBuilder let content: (MetricModel) -> Content

    var body: some View {
        if let m = model.sampler.model(for: id) { content(m) }
    }
}

/// The table's 64 × 14 trend: the kit `Sparkline` on the dashboard's 10-minute window, without
/// area or end dot so dense rows stay calm.
struct TableTrend: View {
    let samples: [MetricSample]

    var body: some View {
        Sparkline(samples: samples, window: 600, showsArea: false, showsEndDot: false, lineWidth: 1)
            .frame(width: 64, height: 14)
    }
}
