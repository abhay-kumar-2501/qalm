import QalmCore
import SwiftUI

/// The sensor inspector v2 (spec 7, ⌘I): grouped blocks for the selected metric (identity,
/// reading, chart, statistics, provenance, limits and related metrics, actions). With no
/// selection it shows a hint and the hub's sensor activity.
struct InspectorView: View {
    @Bindable var model: TelemetryModel

    static let width: CGFloat = 300

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let metric = model.selectedModel {
                    MetricInspector(model: model, metric: metric)
                } else {
                    EmptyInspector(model: model)
                }
            }
            .padding(NativeMetrics.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sensor inspector")
    }
}

/// The inspector with nothing selected: the hint and a "Sensor activity" summary from `hub.load`.
private struct EmptyInspector: View {
    var model: TelemetryModel

    var body: some View {
        Text("Inspector").font(.headline).accessibilityAddTraits(.isHeader)
        Text("Select a card, or press the arrow keys, to see where a number comes from.")
            .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        let _ = model.tick
        VStack(alignment: .leading, spacing: 6) {
            BlockHeading("Sensor activity")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(InspectorContent.activity(model.hub.load), id: \.label) { row in
                    GridRow {
                        Text(row.label).font(.caption).foregroundStyle(.secondary)
                        Text(row.value).font(.caption).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// All blocks for one metric.
private struct MetricInspector: View {
    @Bindable var model: TelemetryModel
    var metric: MetricModel
    @State private var showsNote = false

    private var d: MetricDescriptor { metric.descriptor }

    var body: some View {
        identity
        reading
        if metric.hasTrend {
            Divider()
            chart
        }
        if metric.hasTrend, let stats = metric.stats {
            statistics(stats)
        }
        Divider()
        provenance
        let related = InspectorContent.related(to: d.id, catalog: model.catalog)
        if InspectorContent.limitsText(d) != nil || !related.isEmpty {
            Divider()
            limits(related)
        }
        Divider()
        actions
    }

    // MARK: 1. Identity

    private var identity: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(d.title).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let note = d.note, !note.isEmpty {
                    Button { showsNote.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.borderless)
                        .help("About this metric")
                        .accessibilityLabel("About \(d.title)")
                        .popover(isPresented: $showsNote, arrowEdge: .leading) {
                            Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                                .frame(width: 240, alignment: .leading)
                                .padding(NativeMetrics.padding)
                        }
                }
            }
            Text(d.id.rawValue).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                .accessibilityLabel("Identifier \(d.id.rawValue)")
        }
    }

    // MARK: 2. Reading

    @ViewBuilder private var reading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(preciseValue)
                    .font(metric.reading?.value.number != nil ? .title.weight(.semibold) : .body)
                    .monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(4)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                StatusBadge(metric.state.title, state: metric.state)
            }
            .accessibilityElement(children: .combine)
            Text(InspectorContent.readingLine(metric.reading, age: model.age(of: metric), rate: model.rateLabel(for: metric)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            if let range = d.range, let value = metric.reading?.value.number {
                InspectorScale(value: value, range: range, descriptor: d, stats: metric.stats, state: metric.state)
            }
            if case .vector(let values)? = metric.reading?.value, !values.isEmpty, model.revealedText == nil {
                let coreMap = model.sampler.model(for: "cpu.coreMap")?.reading?.value.text
                VectorElements(elements: InspectorContent.elements(values, descriptor: d, coreMap: coreMap))
            }
        }
    }

    private var preciseValue: String {
        if let revealed = model.revealedText, model.selection == metric.id { return revealed }
        guard let reading = metric.reading else { return "--" }
        return MetricPresentation.preciseText(reading, descriptor: d)
    }

    // MARK: 3. Chart

    private var chart: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Only the 10-minute range exists until the long-history store lands (spec 6.4).
            Text("Last 10 minutes").font(.caption).foregroundStyle(.secondary)
            let end = metric.reading.map { $0.date.addingTimeInterval(model.age(of: metric) ?? 0) }
                ?? metric.samples.last?.date ?? Date()
            InspectorChart(samples: metric.samples, descriptor: d, end: end)
        }
    }

    // MARK: 4. Statistics

    private func statistics(_ stats: SeriesStats) -> some View {
        let cells = InspectorContent.statistics(stats, now: metric.reading?.value.number, descriptor: d)
        let bins = 20
        let current = metric.reading?.value.number.flatMap { stats.bin(of: $0, bins: bins) }
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let cell = cells[row * 3 + column]
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cell.label).font(.caption2).foregroundStyle(.secondary)
                                Text(cell.value).font(.callout).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            InspectorHistogram(counts: stats.histogram(bins: bins), current: current)
        }
    }

    // MARK: 5. Provenance

    private var provenance: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlockHeading("Source")
            HStack(spacing: 6) {
                TagLabel(InspectorContent.classTag(d.source), tint: d.source.isUndocumented ? .muted : .primary)
                Text(InspectorContent.sourceWords(d.source)).font(.callout)
                if let status = InspectorContent.taxonomyStatus(d.id) {
                    TagLabel(status, tint: status == "Verified" ? .normal : .muted)
                }
                if metric.reading?.quality == .estimated { TagLabel("Estimated", tint: .muted) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Text(d.source.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if d.keepsHistory {
                let _ = model.tick
                BufferBar(fill: InspectorContent.bufferFill(count: model.hub.history(d.id).count,
                                                            capacity: model.hub.historyCapacity(d.id)))
            }
            Text(model.capLabel(for: metric)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    // MARK: 6. Limits and related

    private func limits(_ related: [MetricDescriptor]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let limits = InspectorContent.limitsText(d) {
                fact("Limits", limits)
            }
            if !related.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Related").font(.caption).foregroundStyle(.secondary)
                    InspectorFlowLayout(spacing: 6) {
                        ForEach(related, id: \.id) { other in
                            Button(other.title) { model.navigate(to: other.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(other.id.rawValue)
                        }
                    }
                }
            }
        }
    }

    // MARK: 7. Actions

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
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
            HStack(spacing: 8) {
                if let title = model.onDemandTitle {
                    Button(title) { Task { await model.runOnDemand() } }
                        .buttonStyle(.bordered)
                        .disabled(model.onDemandBusy || model.network.isRunning)
                }
                if model.viewMode == .instruments {
                    Button("Show in table", systemImage: "tablecells") { model.showInTable() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Show in instruments", systemImage: "gauge.with.dots.needle.50percent") {
                        model.showInInstruments(metric.id)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Parts

private struct BlockHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }
}

/// The linear engineering scale of the reading block (spec 4.3 in miniature): track, fill to the
/// value from the range's start (from zero for a signed range), a pointer, graduations, threshold
/// ticks and the 10-minute minimum and maximum as witness marks. Private to the inspector; the
/// shared `ScaleBar` of the kit replaces it when it lands.
private struct InspectorScale: View {
    let value: Double
    let range: ClosedRange<Double>
    let descriptor: MetricDescriptor
    let stats: SeriesStats?
    let state: MetricState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 2) {
            Canvas { context, size in
                let w = size.width, trackY: CGFloat = 8, trackH: CGFloat = 6
                func x(_ v: Double) -> CGFloat { CGFloat(MetricPresentation.fraction(v, range: range) ?? 0) * w }
                let track = Path(roundedRect: CGRect(x: 0, y: trackY, width: w, height: trackH), cornerRadius: 3)
                context.fill(track, with: .style(.quaternary))
                let origin = range.lowerBound < 0 && range.upperBound > 0 ? x(0) : 0
                let end = x(value)
                let fill = CGRect(x: min(origin, end), y: trackY, width: abs(end - origin), height: trackH)
                context.fill(Path(roundedRect: fill, cornerRadius: 3), with: .color(state == .normal ? Color.accentColor : state.color))
                // Graduations below the track: major every 25%, minor every 12.5%.
                let grad = contrast == .increased ? GraphicsContext.Shading.style(.secondary) : .color(Color(nsColor: .separatorColor))
                for i in 0...8 {
                    let gx = min(max(CGFloat(i) / 8 * w, 0.5), w - 0.5)
                    let len: CGFloat = i % 2 == 0 ? 6 : 3
                    var p = Path()
                    p.move(to: CGPoint(x: gx, y: trackY + trackH + 1))
                    p.addLine(to: CGPoint(x: gx, y: trackY + trackH + 1 + len))
                    context.stroke(p, with: grad, lineWidth: 1)
                }
                // Thresholds cross the track.
                for (v, s) in [(descriptor.warnAbove, MetricState.caution), (descriptor.criticalAbove, .warning),
                               (descriptor.warnBelow, .caution), (descriptor.criticalBelow, .warning)] {
                    guard let v, range.contains(v) else { continue }
                    context.fill(Path(CGRect(x: x(v) - 1, y: trackY - 2, width: 2, height: trackH + 4)), with: .color(s.color))
                }
                // Witness marks: the 10-minute minimum and maximum, above the track.
                if let stats {
                    for v in [stats.min, stats.max] {
                        context.fill(Path(CGRect(x: x(v) - 0.5, y: 0, width: 1, height: 6)), with: .style(.secondary))
                    }
                }
                // Pointer: a 6 × 5 triangle above the fill end.
                var pointer = Path()
                pointer.move(to: CGPoint(x: end - 3, y: trackY - 5))
                pointer.addLine(to: CGPoint(x: end + 3, y: trackY - 5))
                pointer.addLine(to: CGPoint(x: end, y: trackY))
                pointer.closeSubpath()
                context.fill(pointer, with: .style(.primary))
            }
            .frame(height: 22)
            HStack {
                Text(label(range.lowerBound))
                Spacer()
                Text(label(range.upperBound))
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
        }
        .accessibilityElement()
        .accessibilityLabel("Scale")
        .accessibilityValue("\(label(value)) on a scale from \(label(range.lowerBound)) to \(label(range.upperBound))")
    }

    private func label(_ v: Double) -> String {
        HUDFormat.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits)
    }
}

/// A vector's elements in two columns: label, value and a 40 pt bar.
private struct VectorElements: View {
    let elements: [InspectorContent.Element]

    var body: some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 3) {
            ForEach(elements) { e in
                HStack(spacing: 4) {
                    Text(e.label).font(.caption2).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                    Text(e.text).font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    Capsule().fill(.quaternary).frame(width: 40, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor).frame(width: 40 * e.fraction, height: 4)
                        }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(e.label)
                .accessibilityValue(e.text)
            }
        }
    }
}

/// The 24 pt distribution: one bar per bin, the bin holding the current value at full accent.
private struct InspectorHistogram: View {
    let counts: [Int]
    let current: Int?

    var body: some View {
        Canvas { context, size in
            guard let peak = counts.max(), peak > 0, !counts.isEmpty else { return }
            let slot = size.width / CGFloat(counts.count)
            for (i, count) in counts.enumerated() where count > 0 {
                let h = max(1, size.height * CGFloat(count) / CGFloat(peak))
                let rect = CGRect(x: CGFloat(i) * slot + 0.5, y: size.height - h, width: max(slot - 1, 1), height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(Color.accentColor.opacity(i == current ? 1 : 0.5)))
            }
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Distribution")
        .accessibilityValue(current.map { "\(counts.reduce(0, +)) samples in \(counts.count) bins; the current value is in bin \($0 + 1)" }
                            ?? "\(counts.reduce(0, +)) samples in \(counts.count) bins")
    }
}

/// The buffer fill as ten segments with "600 of 720".
private struct BufferBar: View {
    let fill: InspectorContent.BufferFill

    var body: some View {
        HStack(spacing: 6) {
            Text("Buffer").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach(0..<fill.segments, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(i < fill.filled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                        .frame(width: 6, height: 10)
                }
            }
            Text(fill.caption).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Buffer")
        .accessibilityValue(fill.caption)
    }
}

/// Wraps its children onto as many rows as needed (the "Related" buttons).
struct InspectorFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
