import Charts
import QalmCore
import SwiftUI

/// Pure geometry of the inspector chart: which points are drawn, where the line breaks, the
/// value domain and the threshold rules. Tested without a window.
enum InspectorChartGeometry {
    /// A drawn point: a sample and the unbroken run of samples ("segment") it belongs to.
    struct Point: Identifiable, Equatable {
        let id: Int
        let date: Date
        let value: Double
        let segment: Int
    }

    /// A threshold rule: the value, its state and the annotation ("Caution 95 °C").
    struct Threshold: Identifiable, Equatable {
        let value: Double
        let state: MetricState
        let label: String
        var id: String { label }
    }

    /// The most points the chart draws (spec 12: ≤ 300 marks per chart).
    static let maxPoints = 300

    /// Splits the samples where the gap to the previous one is longer than three typical sample
    /// periods (a gap in samples is a gap in the line, BRAND 10.8). Non-finite samples break the
    /// line too and are dropped. Returns runs in time order.
    static func runs(_ samples: [MetricSample]) -> [[MetricSample]] {
        let intervals = zip(samples.dropFirst(), samples).map { $0.date.timeIntervalSince($1.date) }.filter { $0 > 0 }.sorted()
        let typical = intervals.isEmpty ? 1 : intervals[intervals.count / 2]
        let limit = max(typical * 3, 2)
        var runs: [[MetricSample]] = []
        var current: [MetricSample] = []
        for sample in samples {
            guard sample.value.isFinite else {
                if !current.isEmpty { runs.append(current); current = [] }
                continue
            }
            if let last = current.last, sample.date.timeIntervalSince(last.date) > limit {
                runs.append(current)
                current = []
            }
            current.append(sample)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// The points to draw: each run min-max decimated so the whole chart has at most `maxPoints`.
    static func points(_ samples: [MetricSample], maxPoints: Int = maxPoints) -> [Point] {
        let runs = runs(samples)
        let total = runs.reduce(0) { $0 + $1.count }
        guard total > 0 else { return [] }
        var result: [Point] = []
        for (segment, run) in runs.enumerated() {
            // Share the column budget by sample count; at least one column per run.
            let columns = max(1, (maxPoints / 2) * run.count / total)
            for sample in Decimator.minMax(run, columns: columns) {
                result.append(Point(id: result.count, date: sample.date, value: sample.value, segment: segment))
            }
        }
        return result
    }

    /// The y domain: the samples' span padded 8% each side. A flat series gets ±5% of its value
    /// (±1 at zero). A series that never goes below zero is not padded below zero.
    static func yDomain(_ samples: [MetricSample]) -> ClosedRange<Double> {
        let values = samples.map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let pad = hi > lo ? (hi - lo) * 0.08 : max(abs(lo) * 0.05, 1)
        var lower = lo - pad
        if lo >= 0 { lower = max(lower, 0) }
        return lower...(hi + pad)
    }

    /// The descriptor's thresholds that fall inside `domain` (others would only squash the line).
    static func thresholds(_ d: MetricDescriptor, in domain: ClosedRange<Double>) -> [Threshold] {
        func f(_ v: Double) -> String { TelemetryFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits) }
        var all: [Threshold] = []
        if let v = d.warnAbove { all.append(Threshold(value: v, state: .caution, label: "Caution \(f(v))")) }
        if let v = d.criticalAbove { all.append(Threshold(value: v, state: .warning, label: "Warning \(f(v))")) }
        if let v = d.warnBelow { all.append(Threshold(value: v, state: .caution, label: "Caution \(f(v)) or less")) }
        if let v = d.criticalBelow { all.append(Threshold(value: v, state: .warning, label: "Warning \(f(v)) or less")) }
        return all.filter { domain.contains($0.value) }
    }

    /// What VoiceOver reads: "minimum 29.8 degrees Celsius, maximum 33.1 degrees Celsius", or "No data".
    static func summary(_ samples: [MetricSample], descriptor d: MetricDescriptor) -> String {
        guard let stats = SeriesStats(samples) else { return "No data" }
        let digits = max(d.fractionDigits, 0)
        let unit = HUDAccessibilityText.spokenUnit(d.unit)
        func f(_ v: Double) -> String { [String(format: "%.\(digits)f", v), unit].filter { !$0.isEmpty }.joined(separator: " ") }
        return "minimum \(f(stats.min)), maximum \(f(stats.max)), average \(f(stats.average))"
    }

    /// The point nearest in time to `date`, for the selection callout.
    static func nearest(_ points: [Point], to date: Date) -> Point? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// The inspector's ten-minute chart (spec 7, block 3): Swift Charts, 132 pt, monotone accent line
/// over an area fill, the average and thresholds as rules, the minimum and maximum marked at their
/// points, and a hover callout. Data changes never animate. The selection is local; the shared time
/// cursor of spec 6.3 is not built yet.
struct InspectorChart: View {
    var samples: [MetricSample]
    var descriptor: MetricDescriptor
    /// The right edge of the window ("now").
    var end: Date

    static let height: CGFloat = 132

    @State private var selectedDate: Date?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let points = InspectorChartGeometry.points(samples)
        let domain = InspectorChartGeometry.yDomain(samples)
        let stats = SeriesStats(samples)
        let thresholds = InspectorChartGeometry.thresholds(descriptor, in: domain)
        let start = end.addingTimeInterval(-MetricModel.window)
        let lowest = points.min { $0.value < $1.value }
        let highest = points.max { $0.value < $1.value }
        let selected = selectedDate.flatMap { InspectorChartGeometry.nearest(points, to: $0) }
        Chart {
            ForEach(points) { p in
                if contrast != .increased {
                    AreaMark(x: .value("Time", p.date), yStart: .value("Base", domain.lowerBound),
                             yEnd: .value("Value", p.value), series: .value("Run", p.segment))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.22), Color.accentColor.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                }
                LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("Run", p.segment))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let stats {
                RuleMark(y: .value("Average", stats.average))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .trailing, spacing: 1) {
                        Text("avg").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            ForEach(thresholds) { t in
                RuleMark(y: .value("Threshold", t.value))
                    .foregroundStyle(t.state.color)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, alignment: .leading, spacing: 1) {
                        Text(t.label).font(.caption2).foregroundStyle(t.state.color)
                    }
            }
            if let lowest, let highest, highest.value > lowest.value {
                PointMark(x: .value("Time", lowest.date), y: .value("Value", lowest.value))
                    .symbolSize(16)
                    .foregroundStyle(Color.accentColor)
                    .annotation(position: .bottom, spacing: 2) { pointLabel(lowest.value) }
                PointMark(x: .value("Time", highest.date), y: .value("Value", highest.value))
                    .symbolSize(16)
                    .foregroundStyle(Color.accentColor)
                    .annotation(position: .top, spacing: 2) { pointLabel(highest.value) }
            }
            if let selected {
                RuleMark(x: .value("Selected", selected.date))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 0,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        callout(selected)
                    }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: [start, end.addingTimeInterval(-MetricModel.window / 2), end]) { value in
                AxisGridLine().foregroundStyle(Color(nsColor: .separatorColor))
                AxisValueLabel(anchor: anchor(for: value.index)) {
                    Text(["−10 min", "−5 min", "now"][min(value.index, 2)])
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color(nsColor: .separatorColor))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(TelemetryFormat.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits))
                            .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .animation(nil, value: samples.count)
        .frame(height: Self.height)
        .accessibilityElement()
        .accessibilityLabel("\(descriptor.title), 10 minutes")
        .accessibilityValue(InspectorChartGeometry.summary(samples, descriptor: descriptor))
        .accessibilityChartDescriptor(InspectorChartDescriptor(
            title: descriptor.title, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
            end: end, domain: domain, points: points.map { ($0.date, $0.value) }))
    }

    private func anchor(for index: Int) -> UnitPoint {
        switch index {
        case 0: .topLeading
        case 2: .topTrailing
        default: .top
        }
    }

    private func format(_ v: Double) -> String {
        TelemetryFormat.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                        signed: MetricPresentation.isSigned(descriptor))
    }

    private func pointLabel(_ v: Double) -> some View {
        Text(format(v)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
    }

    private func callout(_ p: InspectorChartGeometry.Point) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(format(p.value)).font(.caption.weight(.semibold)).monospacedDigit()
            Text("\(MetricPresentation.ageLabel(max(end.timeIntervalSince(p.date), 0))) ago")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
    }
}

/// Audio graph for the inspector chart (spec 11): seconds before now against the value.
struct InspectorChartDescriptor: AXChartDescriptorRepresentable {
    let title: String
    let unit: MetricUnit
    let fractionDigits: Int
    let end: Date
    let domain: ClosedRange<Double>
    let points: [(Date, Double)]

    func makeChartDescriptor() -> AXChartDescriptor {
        let unit = unit, digits = fractionDigits
        let x = AXNumericDataAxisDescriptor(title: "Time", range: -MetricModel.window...0, gridlinePositions: []) { seconds in
            "\(Int((-seconds).rounded())) seconds ago"
        }
        let y = AXNumericDataAxisDescriptor(title: title, range: domain, gridlinePositions: []) { value in
            "\(String(format: "%.\(max(digits, 0))f", value)) \(HUDAccessibilityText.spokenUnit(unit))"
        }
        let series = AXDataSeriesDescriptor(name: title, isContinuous: true,
                                            dataPoints: points.map { AXDataPoint(x: $0.0.timeIntervalSince(end), y: $0.1) })
        return AXChartDescriptor(title: "\(title), 10 minutes", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
    }
}
