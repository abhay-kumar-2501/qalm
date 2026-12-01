import QalmCore
import SwiftUI

/// The drill-down (spec 7.3): the metric's ID, full-precision value, ten-minute chart, source,
/// class chips, rate and age, buffer fill, thresholds and note, with the copy buttons.
struct InspectorView: View {
    @Bindable var model: TelemetryModel
    @Environment(\.hudRendering) private var rendering

    static let width: CGFloat = 280

    var body: some View {
        let a11y = rendering.accessibility
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(HUDFormat.label("Detail")).font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.secondaryText(a11y))
                    .accessibilityAddTraits(.isHeader)
                if let metric = model.selectedModel {
                    details(metric)
                } else {
                    Text("Select a card, or press the arrow keys, to see where a number comes from.")
                        .font(HUDFont.prose).foregroundStyle(HUDColor.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(HUDMetrics.cardPadding)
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
            Text(d.title).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
            Text(d.id.rawValue).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary).textSelection(.enabled)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(preciseValue(metric)).font(metric.reading?.value.number != nil ? HUDFont.hero : HUDFont.value)
                .monospacedDigit().foregroundStyle(HUDColor.textPrimary)
                .minimumScaleFactor(0.5).lineLimit(4)
            HUDChip(metric.state.word, state: metric.state)
        }
        .accessibilityElement(children: .combine)
        if metric.hasTrend {
            HUDSparkline(samples: metric.samples, unit: d.unit, fractionDigits: d.fractionDigits, label: "\(d.title), 10 minutes")
                .frame(height: 90)
            if let stats = metric.stats {
                Text("MIN \(format(stats.min, d))  AVG \(format(stats.average, d))  MAX \(format(stats.max, d))")
                    .font(HUDFont.micro).monospacedDigit().foregroundStyle(HUDColor.textSecondary)
            }
        }
        fact("SRC", d.source.detail)
        HStack(spacing: 6) {
            HUDChip("Class \(SourceClass(d.source).rawValue)", tint: .primary)
            HUDChip(MetricPresentation.sourceChip(d.source), tint: d.source.isUndocumented ? .caution : .primary)
            if let leafStatus {
                switch leafStatus {
                case .verified: HUDChip("Verified", tint: .normal)
                case .unverified: HUDChip("Unverified", tint: .caution)
                case .notAvailable: EmptyView()
                }
            }
            if metric.reading?.quality == .estimated { HUDChip("Estimated", tint: .caution) }
        }
        .fixedSize(horizontal: false, vertical: true)
        fact("RATE", "\(model.rateLabel(for: metric)) · AGE \(model.age(of: metric).map(MetricPresentation.ageLabel) ?? "--")")
        if d.keepsHistory { fact("BUF", "\(model.hub.history(d.id).count)/\(model.hub.historyCapacity(d.id))") }
        if let thresholds = thresholdText(d) { fact("LIMITS", thresholds) }
        if let note = d.note { fact("NOTE", note) }
        HStack(spacing: 8) {
            Button("Copy value") { model.copyFocusedValue() }.buttonStyle(.hudPrimary)
            Button("Copy JSON") { model.copyFocusedJSON() }.buttonStyle(.hudSecondary)
        }
        if model.canPinSelection {
            HStack(spacing: 8) {
                Button(model.selectionPinnedToReadout ? "Pinned to menu bar" : "Pin to menu bar",
                       systemImage: model.selectionPinnedToReadout ? "pin.fill" : "pin") { model.toggleReadoutPin() }
                    .buttonStyle(.hudSecondary)
                    .accessibilityValue(model.selectionPinnedToReadout ? "Pinned" : "Not pinned")
                Button(model.selectionPinnedToIsland ? "Pinned to Island" : "Pin to Island",
                       systemImage: model.selectionPinnedToIsland ? "pin.fill" : "pin") { model.toggleIslandPin() }
                    .buttonStyle(.hudSecondary)
                    .accessibilityValue(model.selectionPinnedToIsland ? "Pinned" : "Not pinned")
            }
        }
        if let title = model.onDemandTitle {
            Button(title) { Task { await model.runOnDemand() } }
                .buttonStyle(.hudSecondary)
                .disabled(model.onDemandBusy || model.network.isRunning)
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(HUDFont.label).tracking(HUDFont.labelTracking).foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            Text(value).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary).fixedSize(horizontal: false, vertical: true)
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
