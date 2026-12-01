import QalmCore
import SwiftUI

/// Pure geometry for `DVFSLadder` (spec 4.6): rungs placed linearly by MHz.
enum DVFSLadderGeometry {
    /// 0 (lowest rung, bottom) … 1 (highest rung, top) for a frequency; nil without a table or a value.
    static func position(_ mhz: Double?, table: [Double]) -> Double? {
        guard let mhz, mhz.isFinite, mhz > 0, let lo = table.first, let hi = table.last else { return nil }
        guard hi > lo else { return 0.5 }
        return min(max((mhz - lo) / (hi - lo), 0), 1)
    }

    /// Positions of every rung.
    static func rungs(_ table: [Double]) -> [Double] {
        table.compactMap { position($0, table: table) }
    }

    /// "4.46 GHz", "912 MHz": GHz with two decimals at or above 1000 MHz.
    static func label(_ mhz: Double) -> String {
        mhz >= 1000 ? String(format: "%.2f GHz", mhz / 1000) : "\(Int(mhz.rounded())) MHz"
    }
}

/// A vertical DVFS ladder (spec 4.6): one rung per frequency state, the lowest and highest
/// labelled, a pointer and accent bar at the current residency-weighted frequency, or "Idle"
/// below the lowest rung when the cluster has no reading.
struct DVFSLadder: View {
    var table: [Double]
    var mhz: Double?

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let position = DVFSLadderGeometry.position(mhz, table: table)
        Canvas { context, size in
            let top: CGFloat = 8, bottom = size.height - 16
            let span = bottom - top
            func y(_ f: Double) -> CGFloat { bottom - CGFloat(f) * span }
            let railX: CGFloat = 4
            let ink = InstrumentInk.graduation(contrast)
            for f in DVFSLadderGeometry.rungs(table) {
                var p = Path()
                p.move(to: CGPoint(x: railX, y: y(f)))
                p.addLine(to: CGPoint(x: railX + 10, y: y(f)))
                context.stroke(p, with: .color(ink), lineWidth: 1)
            }
            if let lo = table.first, let hi = table.last {
                for (mhz, f) in [(hi, 1.0), (lo, 0.0)] {
                    let text = context.resolve(Text(String(format: "%.2f", mhz / 1000))
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary))
                    context.draw(text, at: CGPoint(x: railX + 14, y: y(f)), anchor: .leading)
                }
            }
            let pointerY = position.map(y) ?? (bottom + 10)
            var tri = Path()
            tri.move(to: CGPoint(x: railX + 10, y: pointerY))
            tri.addLine(to: CGPoint(x: railX + 16, y: pointerY - 3))
            tri.addLine(to: CGPoint(x: railX + 16, y: pointerY + 3))
            tri.closeSubpath()
            context.fill(tri, with: .color(position == nil ? Color.secondary : Color.accentColor))
            if position != nil {
                context.fill(Path(CGRect(x: railX - 1, y: pointerY - 1, width: 12, height: 2)), with: .color(.accentColor))
            }
        }
        .frame(width: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Frequency ladder")
        .accessibilityValue(mhz.map { "\(DVFSLadderGeometry.label($0)), \(table.count) states" } ?? "Idle")
    }
}

/// One cluster card (spec 4.6): title, load with a sparkline, the DVFS ladder with the current
/// frequency, and power and temperature rows. Two tiles wide, 124 pt tall.
struct ClusterCard: View {

    var title: String
    var load: MetricModel?
    var frequency: MetricModel?
    var power: MetricModel?
    var temperature: MetricModel?
    var table: [Double]
    var selection: MetricID?
    var onSelect: (MetricID) -> Void

    var body: some View {
        let loadValue = load?.reading?.value.number
        let mhz = frequency?.reading?.value.number
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let load {
                    VStack(alignment: .leading, spacing: 2) {
                        let parts = KitText.split(KitText.value(loadValue, load.descriptor))
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(parts.value).font(.title2.weight(.semibold)).monospacedDigit()
                            Text(parts.unit).font(.body).foregroundStyle(.secondary)
                        }
                        Sparkline(samples: load.samples, window: MetricModel.window, color: metricColor(load.state),
                                  label: "\(title) load trend", fractionDigits: 0)
                            .frame(height: 30)
                    }
                    .heroSelectable(selection == load.id, spoken: "\(title) load, \(KitText.spoken(loadValue, load.descriptor))") {
                        onSelect(load.id)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    row(power, symbol: "bolt", label: "Power")
                    row(temperature, symbol: "thermometer.medium", label: "Temperature")
                }
            }
            if !table.isEmpty || frequency != nil {
                VStack(alignment: .leading, spacing: 2) {
                    DVFSLadder(table: table, mhz: mhz)
                    Text(mhz.map(DVFSLadderGeometry.label) ?? "Idle")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                .heroSelectable(frequency.map { selection == $0.id } ?? false,
                                spoken: "\(title) frequency, \(mhz.map(DVFSLadderGeometry.label) ?? "idle")") {
                    if let frequency { onSelect(frequency.id) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: TileHeight.trend - 2 * NativeMetrics.padding)
        .nativeCard()
    }

    @ViewBuilder
    private func row(_ metric: MetricModel?, symbol: String, label: String) -> some View {
        if let metric, let v = metric.reading?.value.number {
            HStack(spacing: 3) {
                Image(systemName: metric.state == .normal ? symbol : metric.state.symbolName)
                    .foregroundStyle(metric.state == .normal ? Color.secondary : metric.state.color)
                Text(KitText.value(v, metric.descriptor)).monospacedDigit()
                    .foregroundStyle(metric.state == .normal ? Color.primary : metric.state.color)
            }
            .font(.caption)
            .heroSelectable(selection == metric.id, spoken: "\(title) \(label.lowercased()), \(KitText.spoken(v, metric.descriptor))",
                            inset: EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2)) { onSelect(metric.id) }
        }
    }
}
