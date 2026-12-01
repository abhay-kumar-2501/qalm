import QalmCore
import SwiftUI

/// The body of a `read_telemetry` tool card (spec 3.4): caption, six tiles from the snapshot, a
/// live line on the newest card while it is on screen, "Show all" and "Open Telemetry".
struct TelemetryCardView: View {
    let cardID: String
    let content: TelemetryCardContent
    let live: TelemetryLiveLink
    @State private var showsAll = false
    @Environment(\.openTelemetry) private var openTelemetry

    private var isLive: Bool { live.activeCardID == cardID }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(content.caption())
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).truncationMode(.tail)
                if content.isTruncated { TagLabel("Truncated", tint: .caution) }
                Spacer(minLength: 4)
                if isLive {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption).foregroundStyle(.indigo)
                        .accessibilityLabel("Live readings")
                }
            }
            if content.tiles.isEmpty {
                Text(content.document.note ?? "The snapshot has no numeric readings.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(content.tiles, id: \.id) { metric in
                        TelemetryTile(metric: metric, live: isLive ? live.values[metric.id] : nil)
                    }
                }
            }
            if showsAll { allMetrics }
            HStack {
                if content.metricCount > content.tiles.count {
                    Button(showsAll ? "Show less" : "Show all \(content.metricCount)") { showsAll.toggle() }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Open Telemetry") { openTelemetry() }.buttonStyle(.link)
            }
            .font(.caption)
        }
        .onAppear { live.cardAppeared(cardID, metricIDs: content.tiles.map(\.id)) }
        .onDisappear { live.cardDisappeared(cardID) }
    }

    private var allMetrics: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(content.groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(group.metrics, id: \.id) { metric in
                        LabeledContent(metric.title) {
                            Text(TelemetryCardContent.valueText(metric)).monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
            }
        }
        .padding(.top, 4)
    }
}

struct TelemetryTile: View {
    let metric: SnapshotDocument.Metric
    /// The live value, only on the card that holds the subscription.
    var live: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(metric.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(TelemetryCardContent.valueText(metric))
                    .font(.title3.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.7)
                if metric.metricState != .normal {
                    // The state symbol stays while the live line takes the word's place.
                    Image(systemName: metric.metricState.symbolName)
                        .font(.caption)
                        .foregroundStyle(metric.metricState.color)
                        .help(metric.metricState.title)
                }
            }
            if let live {
                Text(TelemetryCardContent.liveText(now: live, snapshot: metric.numericValue, unit: metric.unit))
                    .font(.caption.monospacedDigit()).foregroundStyle(.indigo).lineLimit(1)
            } else if metric.metricState != .normal {
                Text(metric.metricState.title)
                    .font(.caption).foregroundStyle(metric.metricState.color)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .nativeCard(padding: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        var text = TelemetryCardContent.valueText(metric)
        if metric.metricState != .normal { text += ", \(metric.metricState.title)" }
        if let live { text += ", " + TelemetryCardContent.liveText(now: live, snapshot: metric.numericValue, unit: metric.unit) }
        return text
    }
}
