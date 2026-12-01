import QalmCore
import SwiftUI

/// The drill-down (spec 7.3): the metric's ID, full-precision value, ten-minute chart, source,
/// class chips, rate and age, buffer fill, thresholds and note, with the copy buttons.
struct InspectorView: View {
    @Bindable var model: TelemetryModel

    static let width: CGFloat = 280

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Detail").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let metric = model.selectedModel {
                    details(metric)
                } else {
                    Text("Select a card, or press the arrow keys, to see where a number comes from.")
                        .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(NativeMetrics.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detail inspector")
    }

    @ViewBuilder private func details(_ metric: MetricModel) -> some View {
        let d = metric.descriptor
        let leafStatus = MetricTaxonomy.leaf(d.id)?.status
        VStack(alignment: .leading, spacing: 4) {
            Text(d.title).font(.title3.weight(.semibold))
            Text(d.id.rawValue).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(preciseValue(metric)).font(metric.reading?.value.number != nil ? .title.weight(.semibold) : .body)
                .monospacedDigit().foregroundStyle(.primary)
                .minimumScaleFactor(0.5).lineLimit(4)
            StatusBadge(metric.state.title, state: metric.state)
        }
        .accessibilityElement(children: .combine)
        if metric.hasTrend {
            TrendChart(samples: metric.samples, unit: d.unit, fractionDigits: d.fractionDigits, label: "\(d.title), 10 minutes")
                .frame(height: 90)
            if let stats = metric.stats {
                Text("Min \(format(stats.min, d))  Avg \(format(stats.average, d))  Max \(format(stats.max, d))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        fact("Source", d.source.detail)
        HStack(spacing: 6) {
            TagLabel("Class \(SourceClass(d.source).rawValue)")
            TagLabel(MetricPresentation.sourceChip(d.source), tint: d.source.isUndocumented ? .muted : .primary)
            if let leafStatus {
                switch leafStatus {
                case .verified: TagLabel("Verified", tint: .normal)
                case .unverified: TagLabel("Unverified", tint: .muted)
                case .notAvailable: EmptyView()
                }
            }
            if metric.reading?.quality == .estimated { TagLabel("Estimated", tint: .muted) }
        }
        .fixedSize(horizontal: false, vertical: true)
        fact("Rate", "\(model.rateLabel(for: metric)) · age \(model.age(of: metric).map(MetricPresentation.ageLabel) ?? "--")")
        if d.keepsHistory { fact("Buffer", "\(model.hub.history(d.id).count)/\(model.hub.historyCapacity(d.id))") }
        if let thresholds = thresholdText(d) { fact("Limits", thresholds) }
        if let note = d.note { fact("Note", note) }
        HStack(spacing: 8) {
            Button("Copy value") { model.copyFocusedValue() }.buttonStyle(.borderedProminent)
            Button("Copy JSON") { model.copyFocusedJSON() }.buttonStyle(.bordered)
        }
        if model.canPinSelection {
            HStack(spacing: 8) {
                Button(model.selectionPinnedToReadout ? "Pinned to menu bar" : "Pin to menu bar",
                       systemImage: model.selectionPinnedToReadout ? "pin.fill" : "pin") { model.toggleReadoutPin() }
                    .buttonStyle(.bordered)
                    .accessibilityValue(model.selectionPinnedToReadout ? "Pinned" : "Not pinned")
                Button(model.selectionPinnedToIsland ? "Pinned to Island" : "Pin to Island",
                       systemImage: model.selectionPinnedToIsland ? "pin.fill" : "pin") { model.toggleIslandPin() }
                    .buttonStyle(.bordered)
                    .accessibilityValue(model.selectionPinnedToIsland ? "Pinned" : "Not pinned")
            }
        }
        if let title = model.onDemandTitle {
            Button(title) { Task { await model.runOnDemand() } }
                .buttonStyle(.bordered)
                .disabled(model.onDemandBusy || model.network.isRunning)
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func preciseValue(_ metric: MetricModel) -> String {
        if let revealed = model.revealedText, model.selection == metric.id { return revealed }
        guard let reading = metric.reading else { return "--" }
        return MetricPresentation.preciseText(reading, descriptor: metric.descriptor)
    }

    private func format(_ value: Double, _ d: MetricDescriptor) -> String {
        HUDFormat.value(value, unit: d.unit, fractionDigits: d.fractionDigits, signed: MetricPresentation.isSigned(d))
    }

    private func thresholdText(_ d: MetricDescriptor) -> String? {
        MetricPresentation.thresholdText(d)
    }
}
