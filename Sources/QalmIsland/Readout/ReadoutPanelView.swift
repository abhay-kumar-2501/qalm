import Observation
import QalmCore
import SwiftUI

/// The readout menu's panel (telemetry spec 8.4): one row per pinned field with a 10-minute
/// trend and its range, and a power line. It exists only while the menu is open: the controller
/// makes it in `menuWillOpen` and drops it in `menuDidClose`, and only then does it hold its one
/// `.live` subscription (a window showing the data is on screen, so the 1 Hz tier is allowed).
///
/// The event-log block of 8.4 is left out: no Core-free hook to the Telemetry feature's log
/// exists (open point 14.2). A row opens Telemetry without selecting the metric (14.1).
@MainActor @Observable final class ReadoutPanelModel {
    struct Row: Identifiable, Equatable {
        var id: MetricID
        var symbol: String?
        var shortLabel: String
        var title: String
        var value: String
        var state: MetricState
        var samples: [MetricSample]
        /// "min – max" over the window; nil without samples.
        var range: String?
    }

    struct PowerSegment: Equatable {
        var symbol: String
        var text: String
    }

    private(set) var rows: [Row] = []
    /// Segments of the power line, joined by an arrow after the first; empty without power metrics.
    private(set) var power: [PowerSegment] = []
    private(set) var powerTail: String?
    private(set) var now = Date()

    @ObservationIgnored private let hub: any SensorHubProviding
    @ObservationIgnored private let fields: [ReadoutPin]
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var token: ObservationToken?

    static let window: TimeInterval = MetricHistory.window
    static let adapter: MetricID = "power.systemIn"
    static let timeRemaining: MetricID = "battery.timeRemaining"

    init(hub: any SensorHubProviding, fields: [ReadoutPin], clock: @escaping () -> Date = { Date() }) {
        self.hub = hub
        self.fields = fields
        self.clock = clock
        refresh()
    }

    /// The metrics the panel shows: every field (and charging substitute) and the power line.
    var ids: Set<MetricID> {
        var ids = Set<MetricID>()
        for field in fields {
            ids.insert(field.metric)
            if let substitute = field.chargingSubstitute { ids.insert(substitute) }
        }
        for id in [ReadoutDefaults.power, ReadoutDefaults.chargingPower, Self.adapter, Self.timeRemaining,
                   ReadoutDefaults.isCharging] where hub.descriptor(id) != nil {
            ids.insert(id)
        }
        return ids
    }

    /// Holds the one `.live` subscription; call when the menu opens.
    func start() {
        guard token == nil else { return }
        let ids = ids
        guard !ids.isEmpty else { return }
        token = hub.subscribe(ids, demand: .live) { [weak self] _ in self?.refresh() }
    }

    /// Cancels the subscription; call when the menu closes.
    func stop() { token = nil }

    var isLive: Bool { token != nil }

    func refresh() {
        now = clock()
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        let start = now.addingTimeInterval(-Self.window)
        rows = fields.compactMap { field in
            let metric = (charging ? field.chargingSubstitute.flatMap { hub.descriptor($0) != nil ? $0 : nil } : nil) ?? field.metric
            guard let descriptor = hub.descriptor(metric) else { return nil }
            let latest = hub.latest(metric)?.value
            let number: Double? = {
                switch latest {
                case .number(let v): v.isFinite ? v : nil
                case .vector(let v): v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
                default: nil
                }
            }()
            let samples = hub.history(metric).filter { $0.date >= start && $0.value.isFinite }
            var range: String?
            if let low = samples.map(\.value).min(), let high = samples.map(\.value).max() {
                range = HUDFormat.value(low, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits) + " – "
                    + HUDFormat.value(high, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits)
            }
            return Row(id: metric, symbol: ReadoutSymbols.symbol(for: descriptor, value: number),
                       shortLabel: descriptor.shortLabel, title: descriptor.title,
                       value: latest.map { HUDFormat.reading($0, descriptor: descriptor) } ?? "--",
                       state: number.map { descriptor.state(for: $0) } ?? .normal,
                       samples: samples, range: range)
        }
        refreshPower()
    }

    private func number(_ id: MetricID) -> Double? {
        guard hub.descriptor(id) != nil, case .number(let v)? = hub.latest(id)?.value, v.isFinite else { return nil }
        return v
    }

    private func watts(_ value: Double, signed: Bool = false) -> String {
        HUDFormat.value(value, unit: .watts, fractionDigits: 1, signed: signed).replacingOccurrences(of: "-", with: "−")
    }

    private func refreshPower() {
        power = []
        powerTail = nil
        guard let system = number(ReadoutDefaults.power) else { return }
        let battery = number(ReadoutDefaults.chargingPower)
        if let adapter = number(Self.adapter), adapter > 0.5 {
            power.append(PowerSegment(symbol: "powerplug.fill", text: "Adapter " + watts(adapter)))
            if let battery { power.append(PowerSegment(symbol: "battery.75percent", text: "Battery " + watts(battery, signed: true))) }
            power.append(PowerSegment(symbol: "laptopcomputer", text: "System " + watts(system)))
        } else {
            if let battery { power.append(PowerSegment(symbol: "battery.75percent", text: "Battery " + watts(battery, signed: true))) }
            power.append(PowerSegment(symbol: "laptopcomputer", text: "System " + watts(system)))
            if let seconds = number(Self.timeRemaining), seconds > 0 { powerTail = Self.duration(seconds) + " left" }
        }
    }

    /// "5 h 12 min", "48 min".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

/// The panel at the top of the readout menu (width 300).
struct ReadoutPanelView: View {
    static let width: CGFloat = 300

    let model: ReadoutPanelModel
    var onSelect: (MetricID) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.rows) { row in
                Button { onSelect(row.id) } label: { rowView(row) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.title)
                    .accessibilityValue(row.state == .normal ? row.value : "\(row.value), \(row.state.title)")
                    .accessibilityHint("Opens Telemetry")
            }
            if !model.power.isEmpty {
                Divider().padding(.vertical, 4)
                powerLine
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(width: Self.width, alignment: .leading)
    }

    private func rowView(_ row: ReadoutPanelModel.Row) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Group {
                if let symbol = row.symbol {
                    Image(systemName: symbol).font(.system(size: 13))
                } else {
                    Text(row.shortLabel).font(.caption2.weight(.medium))
                }
            }
            .frame(width: 18)
            .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.body).lineLimit(1)
                ReadoutSparkline(samples: row.samples, window: ReadoutPanelModel.window, now: model.now)
                    .frame(width: 150, height: 14)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 3) {
                    if row.state != .normal {
                        Image(systemName: row.state.symbolName).font(.caption)
                    }
                    Text(row.value).font(.title3).monospacedDigit().lineLimit(1)
                }
                .foregroundStyle(row.state == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(row.state.color))
                if let range = row.range {
                    Text(range).font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
        .frame(height: 40)
        .contentShape(Rectangle())
    }

    /// One wrapping line: "Adapter 28.6 W → Battery +21.6 W · System 7.1 W".
    private var powerLine: some View {
        var line = Text(verbatim: "")
        for (index, segment) in model.power.enumerated() {
            let lead = index == 0 ? "" : index == 1 ? "  →  " : "  ·  "
            line = Text("\(line)\(lead)\(Image(systemName: segment.symbol)) \(segment.text)")
        }
        if let tail = model.powerTail { line = Text("\(line)  ·  \(tail)") }
        return line
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
    }
}

/// A small line chart on a fixed time window (now − window … now): the line scrolls left and
/// never rescales horizontally; y is the sample span padded 8%. Gaps longer than three sample
/// periods break the line; more samples than two per column are min-max decimated.
struct ReadoutSparkline: View {
    var samples: [MetricSample]
    var window: TimeInterval
    var now: Date

    var body: some View {
        Canvas { context, size in
            let points = Self.points(samples, window: window, now: now, size: size)
            guard !points.isEmpty else { return }
            for run in points {
                var line = Path()
                line.addLines(run)
                if run.count > 1, let first = run.first, let last = run.last {
                    var area = line
                    area.addLine(to: CGPoint(x: last.x, y: size.height))
                    area.addLine(to: CGPoint(x: first.x, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [Color.accentColor.opacity(0.22), Color.accentColor.opacity(0.02)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                }
                context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let end = points.last?.last {
                context.fill(Path(ellipseIn: CGRect(x: end.x - 1.5, y: end.y - 1.5, width: 3, height: 3)), with: .color(.accentColor))
            }
        }
        .accessibilityHidden(true)
    }

    /// Runs of points (a new run after each gap) in view coordinates.
    static func points(_ samples: [MetricSample], window: TimeInterval, now: Date, size: CGSize) -> [[CGPoint]] {
        let start = now.addingTimeInterval(-window)
        let shown = samples.filter { $0.date >= start && $0.date <= now && $0.value.isFinite }
        guard let low = shown.map(\.value).min(), let high = shown.map(\.value).max(), size.width > 0 else { return [] }
        let pad = max((high - low) * 0.08, 1e-9)
        let lo = low - pad, hi = high + pad
        let decimated = decimate(shown, columns: Int(size.width), start: start, window: window)
        let deltas = zip(decimated.dropFirst(), decimated).map { $0.date.timeIntervalSince($1.date) }.sorted()
        let period = deltas.isEmpty ? window : deltas[deltas.count / 2]
        let gap = max(period * 3, 3)
        var runs: [[CGPoint]] = []
        var previous: Date?
        for sample in decimated {
            let point = CGPoint(x: CGFloat(sample.date.timeIntervalSince(start) / window) * size.width,
                                y: size.height - CGFloat((sample.value - lo) / (hi - lo)) * size.height)
            if let previous, sample.date.timeIntervalSince(previous) <= gap, !runs.isEmpty {
                runs[runs.count - 1].append(point)
            } else {
                runs.append([point])
            }
            previous = sample.date
        }
        return runs
    }

    /// At most a minimum and a maximum per pixel column, in time order.
    static func decimate(_ samples: [MetricSample], columns: Int, start: Date, window: TimeInterval) -> [MetricSample] {
        guard columns > 0, samples.count > columns * 2 else { return samples }
        var buckets: [Int: (min: MetricSample, max: MetricSample)] = [:]
        for sample in samples {
            let column = min(columns - 1, max(0, Int(sample.date.timeIntervalSince(start) / window * Double(columns))))
            if let bucket = buckets[column] {
                buckets[column] = (sample.value < bucket.min.value ? sample : bucket.min,
                                   sample.value > bucket.max.value ? sample : bucket.max)
            } else {
                buckets[column] = (sample, sample)
            }
        }
        return buckets.keys.sorted().flatMap { key -> [MetricSample] in
            let bucket = buckets[key]!
            if bucket.min.date == bucket.max.date { return [bucket.min] }
            return bucket.min.date < bucket.max.date ? [bucket.min, bucket.max] : [bucket.max, bucket.min]
        }
    }
}
