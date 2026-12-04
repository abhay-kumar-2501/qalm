import QalmCore
import SwiftUI

/// Pure geometry for `MirrorTrend` (spec 4.10): independent "nice" ceilings, the zero line and the
/// mapping of a value to a y above (series 1) or below (series 2) it.
enum MirrorTrendGeometry {
    /// The smallest 1, 2, 5 × 10ⁿ at or above `value`, never below `minimum`. A non-finite or
    /// non-positive value gives `minimum`.
    static func niceCeiling(_ value: Double, minimum: Double = 1) -> Double {
        let floor = minimum.isFinite && minimum > 0 ? minimum : 1
        guard value.isFinite, value > floor else { return floor }
        let exponent = Foundation.floor(log10(value))
        let base = pow(10, exponent)
        let m = value / base
        let step: Double = m <= 1 ? 1 : m <= 2 ? 2 : m <= 5 ? 5 : 10
        return max(step * base, floor)
    }

    /// The ceiling for a series: the nice ceiling of its largest finite value inside the window.
    static func ceiling(_ samples: [MetricSample], from: Date, to: Date, minimum: Double = 1) -> Double {
        let peak = samples.filter { $0.date >= from && $0.date <= to && $0.value.isFinite }.map(\.value).max() ?? 0
        return niceCeiling(peak, minimum: minimum)
    }

    /// The zero line and the height of each half for a canvas `height` tall, with `inset` kept
    /// free at both outer edges.
    static func layout(height: CGFloat, inset: CGFloat = 2) -> (mid: CGFloat, half: CGFloat) {
        let mid = height / 2
        return (mid, max(mid - inset, 0))
    }

    /// y of a value: above the zero line for series 1, below it (mirrored) for series 2. Negative
    /// and non-finite values sit on the zero line; values above the ceiling clamp to the edge.
    static func y(_ value: Double, ceiling: Double, mid: CGFloat, half: CGFloat, mirrored: Bool) -> CGFloat {
        guard value.isFinite, ceiling > 0 else { return mid }
        let f = CGFloat(min(max(value / ceiling, 0), 1))
        return mirrored ? mid + f * half : mid - f * half
    }

    /// Points of one segment in a canvas `size` box.
    static func points(_ segment: [MetricSample], now: Date, window: TimeInterval, ceiling: Double, size: CGSize,
                       mirrored: Bool) -> [CGPoint] {
        let l = layout(height: size.height)
        return segment.map {
            CGPoint(x: SparklineGeometry.x($0.date, now: now, window: window, width: size.width),
                    y: y($0.value, ceiling: ceiling, mid: l.mid, half: l.half, mirrored: mirrored))
        }
    }
}

/// A two-sided throughput trend (spec 4.10): series 1 (download, read) above a centre zero line,
/// series 2 (upload, write) mirrored below it, each with its own independent nice ceiling printed
/// at its outer edge. Series 1 is accent and solid; series 2 is indigo, dashed, with a plain fill
/// at 0.15. The live values sit at the right edge beside their chevrons, the totals line under
/// the chart, and an optional third readout (storage latency) beside the totals.
///
/// Every readout is a selectable part: tapping calls `onSelect` with its metric and the selected
/// readout wears the accent ring. The chart itself is one accessibility element.
struct MirrorTrend: View {
    /// One readout: a metric's live value, a total, or the third readout.
    struct Readout: Identifiable, Equatable {
        var id: MetricID
        var label: String
        var value: String
        var spoken: String
        /// SF Symbol beside the value (the direction chevron); nil for totals.
        var symbol: String? = nil
    }

    var first: [MetricSample]
    var second: [MetricSample]
    var unit: MetricUnit
    var firstName: String = "Download"
    var secondName: String = "Upload"
    var firstReadout: Readout?
    var secondReadout: Readout?
    /// Totals line under the chart.
    var totals: [Readout] = []
    /// A third readout (storage latency).
    var extra: Readout?
    var window: TimeInterval = 600
    /// The smallest ceiling either half prints (1 kB/s keeps the labels from jittering at idle).
    var minimumCeiling: Double = 1
    /// The shared time cursor; nil while live.
    var cursor: Date? = nil
    /// The right edge of the window; nil is "now".
    var now: Date? = nil
    var selected: MetricID?
    var onSelect: (MetricID) -> Void = { _ in }

    @Environment(\.colorSchemeContrast) private var contrast

    static let chartHeight: CGFloat = 124
    static let readoutWidth: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                chart
                    .frame(height: Self.chartHeight)
                if firstReadout != nil || secondReadout != nil {
                    VStack(alignment: .leading, spacing: 0) {
                        readout(firstReadout)
                        Spacer(minLength: 0)
                        readout(secondReadout)
                    }
                    .frame(width: Self.readoutWidth, height: Self.chartHeight, alignment: .leading)
                }
            }
            if !totals.isEmpty || extra != nil {
                FlowRow(spacing: 14, lineSpacing: 2) {
                    ForEach(totals) { readout(totalLine: $0) }
                    if let extra { readout(totalLine: extra) }
                }
            }
        }
    }

    // MARK: Readouts

    @ViewBuilder private func readout(_ item: Readout?) -> some View {
        if let item {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    if let symbol = item.symbol {
                        Image(systemName: symbol).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(item.value)
                        .font(.title2.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            .heroSelectable(selected == item.id, spoken: item.spoken) { onSelect(item.id) }
        }
    }

    private func readout(totalLine item: Readout) -> some View {
        HStack(spacing: 4) {
            Text(item.label).font(.caption).foregroundStyle(.secondary)
            Text(item.value).font(.caption).monospacedDigit().foregroundStyle(.primary)
        }
        .lineLimit(1)
        .heroSelectable(selected == item.id, spoken: item.spoken) { onSelect(item.id) }
    }

    // MARK: Chart

    private var chart: some View {
        let now = self.now ?? Date()
        return Canvas { context, size in
            draw(&context, size: size, now: now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(firstName) and \(secondName) trend")
        .accessibilityValue("\(firstName), \(TrendChart.summary(first, fractionDigits: 0)). \(secondName), \(TrendChart.summary(second, fractionDigits: 0))")
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, now: Date) {
        guard size.width > 8, size.height > 8 else { return }
        let from = now.addingTimeInterval(-window)
        let columns = max(Int(size.width), 1)
        let l = MirrorTrendGeometry.layout(height: size.height)
        let ceilingA = MirrorTrendGeometry.ceiling(first, from: from, to: now, minimum: minimumCeiling)
        let ceilingB = MirrorTrendGeometry.ceiling(second, from: from, to: now, minimum: minimumCeiling)

        // Zero line.
        var zero = Path()
        zero.move(to: CGPoint(x: 0, y: l.mid))
        zero.addLine(to: CGPoint(x: size.width, y: l.mid))
        context.stroke(zero, with: .color(InstrumentInk.graduation(contrast)), lineWidth: 1)

        func segments(_ samples: [MetricSample]) -> [[MetricSample]] {
            SparklineGeometry.segments(samples).map { Decimator.minMax($0, columns: columns, from: from, to: now) }
                .filter { !$0.isEmpty }
        }

        for (samples, ceiling, mirrored) in [(second, ceilingB, true), (first, ceilingA, false)] {
            for segment in segments(samples) {
                let p = MirrorTrendGeometry.points(segment, now: now, window: window, ceiling: ceiling, size: size, mirrored: mirrored)
                let color: Color = mirrored ? .indigo : .accentColor
                guard p.count > 1, let a = p.first, let b = p.last else {
                    if let only = p.first {
                        context.fill(Path(ellipseIn: CGRect(x: only.x - 1, y: only.y - 1, width: 2, height: 2)), with: .color(color))
                    }
                    continue
                }
                let line = SparklineGeometry.monotonePath(p)
                if contrast != .increased {
                    var area = line
                    area.addLine(to: CGPoint(x: b.x, y: l.mid))
                    area.addLine(to: CGPoint(x: a.x, y: l.mid))
                    area.closeSubpath()
                    if mirrored {
                        context.fill(area, with: .color(color.opacity(0.15)))
                    } else {
                        context.fill(area, with: .linearGradient(
                            Gradient(colors: [color.opacity(0.22), color.opacity(0.02)]),
                            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: l.mid)))
                    }
                }
                let style = mirrored
                    ? StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [4, 3])
                    : StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                context.stroke(line, with: .color(color), style: style)
            }
        }

        // Live end dots.
        for (samples, ceiling, mirrored) in [(first, ceilingA, false), (second, ceilingB, true)] {
            if let last = segments(samples).last?.last {
                let p = MirrorTrendGeometry.points([last], now: now, window: window, ceiling: ceiling, size: size, mirrored: mirrored)[0]
                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)),
                             with: .color(mirrored ? .indigo : .accentColor))
            }
        }

        // Outer-edge ceilings.
        func label(_ ceiling: Double) -> GraphicsContext.ResolvedText {
            context.resolve(Text(TelemetryFormat.value(ceiling, unit: unit, fractionDigits: 0))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary))
        }
        context.draw(label(ceilingA), at: CGPoint(x: 2, y: 0), anchor: .topLeading)
        context.draw(label(ceilingB), at: CGPoint(x: 2, y: size.height), anchor: .bottomLeading)

        if let cursor {
            let x = SparklineGeometry.x(cursor, now: now, window: window, width: size.width)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(.secondary), lineWidth: 1)
        }
    }
}
