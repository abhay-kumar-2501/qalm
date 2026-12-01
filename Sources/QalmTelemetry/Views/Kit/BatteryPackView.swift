import QalmCore
import SwiftUI

/// Pure arithmetic for `BatteryPackView` (spec 4.9).
enum BatteryPackGeometry {
    /// Each cell's deviation from the mean in millivolts (cells in volts).
    static func deviations(_ cells: [Double]) -> [Double] {
        let finite = cells.filter(\.isFinite)
        guard !finite.isEmpty else { return cells.map { _ in 0 } }
        let mean = finite.reduce(0, +) / Double(finite.count)
        return cells.map { $0.isFinite ? ($0 - mean) * 1000 : 0 }
    }

    /// "+1 mV", "−2 mV", "0 mV".
    static func deviationText(_ mv: Double) -> String {
        let r = Int(mv.rounded())
        return r > 0 ? "+\(r) mV" : r < 0 ? "−\(-r) mV" : "0 mV"
    }

    /// "14–82%" → 14...82; nil when it does not parse.
    static func dailyRange(_ text: String?) -> ClosedRange<Double>? {
        guard let text else { return nil }
        let digits = text.replacingOccurrences(of: "%", with: "")
            .components(separatedBy: CharacterSet(charactersIn: "–-—"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard digits.count == 2, let a = Double(digits[0]), let b = Double(digits[1]) else { return nil }
        return min(a, b)...max(a, b)
    }

    /// The "not charging" reason only when it says something ("none", "0" and empty say nothing).
    static func notChargingReason(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return ["none", "0", "no", "false"].contains(text.lowercased()) ? nil : text
    }

    /// A 0…1 fraction of `value` over `total`, clamped; nil without both.
    static func ratio(_ value: Double?, _ total: Double?) -> Double? {
        guard let value, let total, total > 0, value.isFinite else { return nil }
        return min(max(value / total, 0), 1)
    }
}

/// The battery as its real series pack (spec 4.9): one cell outline per element of
/// `battery.cellVoltages` with voltage and deviation, an imbalance bracket, the electrical line;
/// a health ring with cycles and capacity; and the charge column.
struct BatteryPackView: View {
    var reader: HeroReader

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                pack.frame(minWidth: 300)
                Divider()
                health.frame(width: 150)
                Divider()
                charge.frame(width: 170)
            }
            VStack(alignment: .leading, spacing: 12) {
                pack
                HStack(alignment: .top, spacing: 16) {
                    health.frame(width: 150)
                    charge.frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeCard()
    }

    // MARK: Pack

    @ViewBuilder private var pack: some View {
        let cells = reader.value("battery.cellVoltages")?.vector ?? []
        VStack(alignment: .leading, spacing: 6) {
            Text("Cells").font(.subheadline).foregroundStyle(.secondary)
            if !cells.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    imbalanceBracket(count: cells.count)
                    cellRow(cells)
                        .heroSelectable(reader.selected("battery.cellVoltages"), spoken: spokenCells(cells)) {
                            reader.select("battery.cellVoltages")
                        }
                }
            }
            electricalLine
        }
    }

    private func cellRow(_ cells: [Double]) -> some View {
        let deviations = BatteryPackGeometry.deviations(cells)
        let fill = (reader.number("battery.percent") ?? 0) / 100
        return HStack(spacing: 0) {
            terminal("+")
            ForEach(Array(cells.enumerated()), id: \.offset) { i, v in
                if i > 0 { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 10, height: 1) }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.accentColor.opacity(0.35))
                        .frame(width: max(84 * min(max(fill, 0), 1) - 2, 0)).padding(1)
                    VStack(spacing: 0) {
                        Text(String(format: "%.3f V", v)).font(.callout).monospacedDigit()
                        Text(BatteryPackGeometry.deviationText(deviations[i])).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(width: 84, height: 40)
            }
            terminal("−")
        }
    }

    private func terminal(_ sign: String) -> some View {
        Text(sign).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
    }

    @ViewBuilder private func imbalanceBracket(count: Int) -> some View {
        if let m = reader.metric("battery.cellImbalance"), let v = m.reading?.value.number {
            let width = CGFloat(count) * 84 + CGFloat(max(count - 1, 0)) * 10
            VStack(spacing: 1) {
                HStack(spacing: 3) {
                    if m.state != .normal { Image(systemName: m.state.symbolName).foregroundStyle(m.state.color) }
                    Text("Imbalance \(KitText.value(v, m.descriptor))").monospacedDigit()
                        .foregroundStyle(m.state == .normal ? Color.secondary : m.state.color)
                }
                .font(.caption)
                Canvas { context, size in
                    var p = Path()
                    p.move(to: CGPoint(x: 0.5, y: size.height)); p.addLine(to: CGPoint(x: 0.5, y: 0.5))
                    p.addLine(to: CGPoint(x: size.width - 0.5, y: 0.5)); p.addLine(to: CGPoint(x: size.width - 0.5, y: size.height))
                    context.stroke(p, with: .color(m.state == .normal ? Color(nsColor: .separatorColor) : m.state.color), lineWidth: 1)
                }
                .frame(height: 4)
            }
            .frame(width: width)
            .padding(.leading, 12)
            .heroSelectable(reader.selected(m.id), spoken: reader.spoken(m.id, label: "Cell imbalance"),
                            inset: EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2)) { reader.select(m.id) }
        }
    }

    @ViewBuilder private var electricalLine: some View {
        let parts: [(MetricID, String)] = [("battery.voltage", "Voltage"), ("battery.amperage", "Current"), ("battery.power", "Power")]
        HStack(spacing: 6) {
            ForEach(parts.filter { reader.formatted($0.0) != nil }, id: \.0) { id, label in
                Text(reader.formatted(id) ?? "").font(.caption).monospacedDigit()
                    .heroSelectable(reader.selected(id), spoken: reader.spoken(id, label: label),
                                    inset: EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2)) { reader.select(id) }
            }
        }
        .foregroundStyle(.secondary)
    }

    private func spokenCells(_ cells: [Double]) -> String {
        "Cell voltages, " + cells.map { String(format: "%.3f volts", $0) }.joined(separator: ", ")
    }

    // MARK: Health

    @ViewBuilder private var health: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Health").font(.subheadline).foregroundStyle(.secondary)
            if let m = reader.metric("battery.health"), let v = m.reading?.value.number {
                RingGauge(fraction: v / 100, color: metricColor(m.state))
                    .frame(width: 72, height: 72)
                    .overlay {
                        Text(KitText.value(v, m.descriptor, digits: 0)).font(.body.weight(.semibold)).monospacedDigit()
                    }
                    .heroSelectable(reader.selected(m.id), spoken: reader.spoken(m.id, label: "Battery health"),
                                    cornerRadius: 40) { reader.select(m.id) }
            }
            if let cycles = reader.number("battery.cycles") {
                let design = reader.number("battery.designCycles")
                VStack(alignment: .leading, spacing: 2) {
                    Text(design.map { "Cycles \(Int(cycles)) of \(Self.grouped($0))" } ?? "Cycles \(Int(cycles))")
                        .font(.caption).monospacedDigit()
                    if let f = BatteryPackGeometry.ratio(cycles, design) {
                        ProgressBar(fraction: f).frame(height: 4)
                    }
                }
                .heroSelectable(reader.selected("battery.cycles"), spoken: reader.spoken("battery.cycles", label: "Cycle count")) {
                    reader.select("battery.cycles")
                }
            }
            if let cap = reader.number("battery.maxCapacity") {
                let design = reader.number("battery.designCapacity")
                Text(design.map { "Capacity \(Self.grouped(cap)) of \(Self.grouped($0)) mAh" } ?? "Capacity \(Self.grouped(cap)) mAh")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .heroSelectable(reader.selected("battery.maxCapacity"),
                                    spoken: reader.spoken("battery.maxCapacity", label: "Full-charge capacity")) {
                        reader.select("battery.maxCapacity")
                    }
            }
        }
    }

    static func grouped(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))"
    }

    // MARK: Charge

    @ViewBuilder private var charge: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Charge").font(.subheadline).foregroundStyle(.secondary)
            MetricReadout(reader: reader, id: "battery.rawCharge", label: "Charge (raw)")
            if let text = reader.value("battery.dailySoc")?.text {
                let range = BatteryPackGeometry.dailyRange(text)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Today \(text)").font(.caption).monospacedDigit()
                    if let range {
                        ScaleBar(value: nil, range: 0...100, band: range, label: "Today's charge range")
                    }
                }
                .heroSelectable(reader.selected("battery.dailySoc"), spoken: "Today's charge range, \(text)") {
                    reader.select("battery.dailySoc")
                }
            }
            MetricReadout(reader: reader, id: "thermal.battery", label: "Temperature")
            MetricReadout(reader: reader, id: "battery.chargeLimit", label: "Charge limit")
            if let reason = BatteryPackGeometry.notChargingReason(reader.value("battery.notChargingReason")?.text) {
                StatusBadge("Not charging: \(reason)", state: .caution)
                    .heroSelectable(reader.selected("battery.notChargingReason"), spoken: "Not charging, \(reason)") {
                        reader.select("battery.notChargingReason")
                    }
            }
        }
    }
}

/// A thin progress bar on the track colour.
struct ProgressBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(InstrumentInk.track)
                Capsule().fill(Color.accentColor).frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .accessibilityHidden(true)
    }
}
