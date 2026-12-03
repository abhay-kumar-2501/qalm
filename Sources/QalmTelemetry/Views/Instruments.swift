import Charts
import QalmCore
import SwiftUI

// Instruments for the dashboard (spec 7.2), drawn the native way: system text styles, semantic
// and accent colours, Swift Charts for trends, `Gauge` for levels. The spec's "attitude
// indicator" is a balance level and its "annunciator" a status grid.

/// Pure geometry for `BalanceGauge`.
public enum BalanceGeometry {
    /// The symmetric half-range for a value: the descriptor's range when it has one around zero,
    /// otherwise the next "nice" step above the value, never below `floor`.
    public static func halfRange(value: Double, range: ClosedRange<Double>?, floor: Double = 10) -> Double {
        if let range, range.lowerBound < 0, range.upperBound > 0 { return max(abs(range.lowerBound), range.upperBound) }
        let magnitude = abs(value.isFinite ? value : 0)
        var step = floor
        while step < magnitude { step *= 2 }
        return step
    }

    /// The filled span as fractions of the track width, from the centre (0.5) to the value:
    /// `(start, end)` with start <= end.
    public static func span(value: Double, halfRange: Double) -> (start: Double, end: Double) {
        guard halfRange > 0, value.isFinite else { return (0.5, 0.5) }
        let t = min(max(value / halfRange, -1), 1) * 0.5
        return t >= 0 ? (0.5, 0.5 + t) : (0.5 + t, 0.5)
    }
}

/// The colour a metric draws in: the accent colour while normal, the state colour otherwise.
func metricColor(_ state: MetricState) -> Color {
    state == .normal ? .accentColor : state.color
}

/// A label over a value and its unit. The value is tinted and marked with a symbol when its state
/// is not normal, so the state never rests on colour alone. One VoiceOver element.
struct ValueReadout: View {
    var label: String
    var value: String
    var unit: String = ""
    var spokenUnit: String? = nil
    var state: MetricState? = nil

    /// From a number and its descriptor: formatted with `HUDFormat`, the number and unit split on
    /// the thin space. The state defaults to the descriptor's thresholds.
    init(_ number: Double, descriptor: MetricDescriptor, label: String? = nil, signed: Bool = false, state: MetricState? = nil) {
        let formatted = TelemetryFormat.value(number, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits, signed: signed)
        let parts = Self.split(formatted)
        self.init(label: label ?? descriptor.title, value: parts.value, unit: parts.unit,
                  spokenUnit: HUDAccessibilityText.spokenUnit(descriptor.unit), state: state ?? descriptor.state(for: number))
    }

    init(label: String, value: String, unit: String = "", spokenUnit: String? = nil, state: MetricState? = nil) {
        self.label = label
        self.value = value
        self.unit = unit
        self.spokenUnit = spokenUnit
        self.state = state
    }

    /// Splits "41.2 °C" (thin space) into ("41.2", "°C").
    static func split(_ formatted: String) -> (value: String, unit: String) {
        guard let range = formatted.range(of: HUDFormat.thinSpace) else { return (formatted, "") }
        return (String(formatted[..<range.lowerBound]), String(formatted[range.upperBound...]))
    }

    var spokenPhrase: String {
        HUDAccessibilityText.phrase(label: label, value: value, unit: spokenUnit ?? unit, state: state)
    }

    var body: some View {
        let alert = state.flatMap { $0 == .normal ? nil : $0 }
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let alert {
                    Image(systemName: alert.symbolName)
                        .font(.subheadline)
                        .foregroundStyle(alert.color)
                }
                Text(value)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(alert?.color ?? .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenPhrase)
    }
}

/// A trend line over the last minutes, with an area fill down to the lowest value and an optional
/// dashed second series in indigo (Swift Charts). One accessibility element.
struct TrendChart: View {
    var samples: [MetricSample]
    var secondary: [MetricSample] = []
    var color: Color = .accentColor
    var unit: MetricUnit = .none
    var fractionDigits: Int = 1
    var label: String = "Trend"
    /// Shows value labels on the leading edge; compact cards leave them out.
    var showsAxis: Bool = true

    private struct Point: Identifiable {
        var id: Int
        var date: Date
        var value: Double
    }

    /// The value span of the finite samples, nil when there are none.
    static func range(_ samples: [MetricSample]) -> ClosedRange<Double>? {
        let values = samples.map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return nil }
        return lo...hi
    }

    /// What VoiceOver reads: "last 10 minutes: minimum 29.8, maximum 33.1" (or "no data").
    static func summary(_ samples: [MetricSample], fractionDigits: Int = 1) -> String {
        guard let range = range(samples), let first = samples.map(\.date).min(), let last = samples.map(\.date).max() else {
            return "no data"
        }
        let seconds = last.timeIntervalSince(first)
        func plural(_ n: Int, _ unit: String) -> String { "last \(n) \(unit)\(n == 1 ? "" : "s")" }
        let span = seconds < 1 ? "latest reading"
            : seconds < 60 ? plural(Int(seconds.rounded()), "second")
            : seconds < 3600 ? plural(Int((seconds / 60).rounded()), "minute")
            : plural(Int((seconds / 3600).rounded()), "hour")
        let digits = max(0, fractionDigits)
        let lo = String(format: "%.\(digits)f", range.lowerBound), hi = String(format: "%.\(digits)f", range.upperBound)
        return "\(span): minimum \(lo), maximum \(hi)"
    }

    private static func points(_ samples: [MetricSample]) -> [Point] {
        samples.enumerated().compactMap { i, s in s.value.isFinite ? Point(id: i, date: s.date, value: s.value) : nil }
    }

    var body: some View {
        let primary = Self.points(samples)
        let second = Self.points(secondary)
        let range = Self.range(samples + secondary) ?? 0...1
        let low = range.lowerBound
        let high = range.upperBound > low ? range.upperBound : low + 1
        Chart {
            ForEach(primary) { p in
                AreaMark(x: .value("Time", p.date), yStart: .value("Base", low), yEnd: .value("Value", p.value))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.25), color.opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
            }
            ForEach(second) { p in
                LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("Series", "Secondary"))
                    .foregroundStyle(Color.indigo)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3]))
                    .interpolationMethod(.monotone)
            }
            ForEach(primary) { p in
                LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("Series", "Primary"))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: low...high)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [low, high]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(TelemetryFormat.value(v, unit: unit, fractionDigits: fractionDigits)).monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis(showsAxis ? .visible : .hidden)
        .chartLegend(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Self.summary(samples, fractionDigits: fractionDigits))
    }
}

/// A linear level (0...1) as a native capacity gauge.
struct LevelGauge: View {
    var level: Double
    var color: Color = .accentColor
    var label: String

    var body: some View {
        let clamped = min(max(level.isFinite ? level : 0, 0), 1)
        Gauge(value: clamped) { Text(label) }
            .gaugeStyle(.linearCapacity)
            .labelsHidden()
            .tint(color)
            .accessibilityLabel(label)
            .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
    }
}

/// A centred level: charging fills to the right, discharging to the left, in the accent colour
/// either way (the direction is a word, not a state colour), with a separator at zero.
struct BalanceGauge: View {
    var value: Double
    var halfRange: Double
    var unit: MetricUnit
    var positiveWord: String
    var negativeWord: String
    var fractionDigits: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let trackHeight: CGFloat = 6

    var body: some View {
        let span = BalanceGeometry.span(value: value, halfRange: halfRange)
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let w = proxy.size.width, h = Self.trackHeight
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                        .frame(height: h)
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(w * (span.end - span.start), span.end > span.start ? h : 0), height: h)
                        .offset(x: w * span.start)
                    Rectangle().fill(Color(nsColor: .separatorColor))
                        .frame(width: 1, height: h + 8)
                        .offset(x: w / 2 - 0.5)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 20)
            HStack {
                Text(TelemetryFormat.value(-halfRange, unit: unit, fractionDigits: 0))
                Spacer()
                Text(value >= 0 ? positiveWord : negativeWord).foregroundStyle(.secondary)
                Spacer()
                Text(TelemetryFormat.value(halfRange, unit: unit, fractionDigits: 0))
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.tertiary)
        }
        .animation(reduceMotion ? nil : .default, value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power balance")
        .accessibilityValue("\(TelemetryFormat.value(value, unit: unit, fractionDigits: fractionDigits, signed: true)), \(value >= 0 ? positiveWord : negativeWord)")
    }
}

/// The annunciator as a status grid: a lit lamp is a `StatusBadge` (its state symbol in the state
/// colour), an unlit one a hollow circle in tertiary text. VoiceOver reads the label and state.
struct StatusGrid: View {
    var lamps: [AnnunciatorLamp]

    /// What VoiceOver reads for a lamp: "VPN, on", "Thermal, caution", "Camera in use, off".
    static func spoken(_ lamp: AnnunciatorLamp) -> String {
        "\(lamp.label), \(lamp.level.map { $0 == .normal ? "on" : $0.rawValue } ?? "off")"
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(lamps) { lamp in
                Group {
                    if let level = lamp.level {
                        StatusBadge(lamp.label, state: level)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "circle").accessibilityHidden(true)
                            Text(lamp.label)
                        }
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.spoken(lamp))
            }
        }
    }
}

/// The parts of a whole (memory: app, wired, compressed, cached, free) as one capsule on a
/// quaternary bed. Parts are told apart by series colours in their fixed order and by the legend;
/// a part without a colour shows as bed (free).
struct SegmentedBar: View {
    struct Part: Identifiable, Equatable {
        var id: String
        var label: String
        var value: Double
        /// nil draws no fill: the part shows as the bed (free space).
        var color: Color?
    }
    var parts: [Part]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let total = max(parts.map(\.value).filter { $0.isFinite && $0 > 0 }.reduce(0, +), 1)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        Rectangle().fill(part.color ?? Color.clear)
                            .frame(width: max(proxy.size.width * CGFloat(max(part.value, 0) / total), 0))
                    }
                    Spacer(minLength: 0)
                }
                .background(.quaternary)
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack(spacing: 12) {
                ForEach(parts) { part in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(part.color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.quaternary))
                            .frame(width: 8, height: 8)
                        Text(part.label).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .default, value: parts)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.map { "\($0.label) \(Int($0.value.rounded()))" }.joined(separator: ", "))
    }
}

/// One bar per element of a vector reading (per-core load, cell voltages), as a Swift Charts bar chart.
struct VectorBars: View {
    var values: [Double]
    var range: ClosedRange<Double>?
    var color: Color = .accentColor

    /// 0...1 heights for the bars: against `range` when given, otherwise against the series' own span.
    static func heights(_ values: [Double], range: ClosedRange<Double>?) -> [Double] {
        let finite = values.map { $0.isFinite ? $0 : 0 }
        guard !finite.isEmpty else { return [] }
        let lo = range?.lowerBound ?? min(finite.min() ?? 0, 0)
        var hi = range?.upperBound ?? (finite.max() ?? 1)
        if hi <= lo { hi = lo + 1 }
        return finite.map { min(max(($0 - lo) / (hi - lo), 0), 1) }
    }

    var body: some View {
        let heights = Self.heights(values, range: range)
        Chart {
            ForEach(Array(heights.enumerated()), id: \.offset) { i, h in
                BarMark(x: .value("Element", String(i + 1)), y: .value("Level", max(h, 0.02)), width: .ratio(0.6))
                    .foregroundStyle(color)
                    .cornerRadius(2)
            }
        }
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
        .accessibilityHidden(true)
    }
}
