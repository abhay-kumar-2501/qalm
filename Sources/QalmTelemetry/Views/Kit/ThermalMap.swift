import QalmCore
import SwiftUI

/// Pure layout and mapping for the Thermal page instruments (spec 4.8).
enum ThermalMapGeometry {
    /// The chassis outline: the 304 × 215 mm footprint at about 1 pt per mm.
    static let outline = CGRect(x: 0, y: 0, width: 300, height: 212)
    static let hinge = CGRect(x: 6, y: 4, width: 288, height: 8)
    static let board = CGRect(x: 50, y: 18, width: 200, height: 52)
    static let pack = CGRect(x: 20, y: 84, width: 260, height: 120)
    static let trackpad = CGRect(x: 96, y: 146, width: 108, height: 56)

    /// Region frames (illustrative placement).
    static let regions: [String: CGRect] = [
        "thermal.vrm": CGRect(x: 54, y: 22, width: 40, height: 44),
        "thermal.soc.max": CGRect(x: 98, y: 22, width: 62, height: 44),
        "thermal.ssd": CGRect(x: 164, y: 22, width: 38, height: 44),
        "thermal.wifi": CGRect(x: 206, y: 22, width: 40, height: 44),
        "thermal.battery": CGRect(x: 28, y: 92, width: 244, height: 46),
    ]

    /// The five pressure levels, top to bottom.
    static let pressureLevels = ["Nominal", "Moderate", "Heavy", "Trapping", "Sleeping"]

    /// Index of a `thermal.pressure` text in the ladder (case-insensitive); nil when unknown.
    static func pressureIndex(_ text: String?) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        return pressureLevels.firstIndex { $0.lowercased() == text }
    }

    /// State of a pressure level: nominal normal, moderate caution, heavy and worse warning.
    static func pressureState(_ index: Int) -> MetricState {
        index == 0 ? .normal : index == 1 ? .caution : .warning
    }

    /// "54 °C below the caution limit" / "3 °C over the caution limit".
    static func headroomText(_ value: Double?, limit: Double?) -> String? {
        guard let value, let limit, value.isFinite else { return nil }
        let d = limit - value
        return d >= 0 ? "\(Int(d.rounded())) °C below the caution limit" : "\(Int((-d).rounded())) °C over the caution limit"
    }

    /// "24 sensors · 26.6 to 32.3 °C · spread 5.7 °C".
    static func sensorSummary(_ values: [Double]) -> String? {
        let v = values.filter(\.isFinite)
        guard let lo = v.min(), let hi = v.max() else { return nil }
        func f(_ x: Double) -> String { String(format: "%.1f", x) }
        return "\(v.count) sensors · \(f(lo)) to \(f(hi)) °C · spread \(f(hi - lo)) °C"
    }

    /// "PASSIVE · NO FAN" → ["Passive", "No fan"]: the cooling text as sentence-case tags.
    static func coolingTags(_ text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        return text.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map {
            let lower = $0.lowercased()
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
    }
}

/// A top-down outline of the Mac with one region per temperature the probes have (spec 4.8):
/// hairline hinge, logic board, battery pouches and a dashed trackpad; regions filled with the
/// intensity ramp on their descriptor range, state fills at caution and warning, the ambient
/// temperature as a badge outside. Schematic, not to scale.
struct ThermalMap: View {
    var metrics: [MetricID: MetricModel]
    var selection: MetricID?
    var onSelect: (MetricID) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    static let regionTitles: [MetricID: String] = [
        "thermal.soc.max": "SoC", "thermal.vrm": "VRM", "thermal.ssd": "SSD", "thermal.wifi": "Wi-Fi",
        "thermal.battery": "Battery",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ambientBadge
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in draw(&context) }
                    .accessibilityHidden(true)
                ForEach(Array(ThermalMapGeometry.regions.keys.sorted()), id: \.self) { key in
                    region(MetricID(key))
                }
            }
            .frame(width: ThermalMapGeometry.outline.width, height: ThermalMapGeometry.outline.height)
            Text("Schematic, not to scale. Sensor sites are illustrative.").font(.caption2).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Thermal map, schematic")
    }

    @ViewBuilder private var ambientBadge: some View {
        if let m = metrics["thermal.ambient"], let v = m.reading?.value.number {
            HStack(spacing: 4) {
                Image(systemName: "wind").foregroundStyle(.secondary)
                Text("Ambient").foregroundStyle(.secondary)
                Text(KitText.value(v, m.descriptor)).monospacedDigit()
            }
            .font(.caption)
            .heroSelectable(selection == m.id, spoken: "Ambient, \(KitText.spoken(v, m.descriptor))") { onSelect(m.id) }
        }
    }

    private func draw(_ context: inout GraphicsContext) {
        let ink = InstrumentInk.graduation(contrast)
        context.stroke(Path(roundedRect: ThermalMapGeometry.outline.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 14), with: .color(ink), lineWidth: 1)
        context.stroke(Path(roundedRect: ThermalMapGeometry.hinge, cornerRadius: 3), with: .color(ink), lineWidth: 1)
        context.stroke(Path(roundedRect: ThermalMapGeometry.board, cornerRadius: 4), with: .color(ink), lineWidth: 1)
        let pack = ThermalMapGeometry.pack
        let pouch = (pack.width - 3 * 4) / 4
        for i in 0..<4 {
            let rect = CGRect(x: pack.minX + CGFloat(i) * (pouch + 4), y: pack.minY, width: pouch, height: pack.height)
            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(ink.opacity(0.7)), lineWidth: 1)
        }
        context.stroke(Path(roundedRect: ThermalMapGeometry.trackpad, cornerRadius: 6), with: .color(ink),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        let increased = contrast == .increased
        for (key, rect) in ThermalMapGeometry.regions {
            guard let m = metrics[MetricID(key)], let v = m.reading?.value.number else { continue }
            let shape = Path(roundedRect: rect, cornerRadius: 5)
            let range = m.descriptor.range ?? 20...110
            switch m.state {
            case .caution: context.fill(shape, with: .color(.orange.opacity(0.35)))
            case .warning: context.fill(shape, with: .color(.red.opacity(0.40)))
            case .normal: context.fill(shape, with: .color(IntensityRamp.color(IntensityRamp.fraction(v, in: range), increasedContrast: increased)))
            }
            if selection == m.id {
                context.stroke(Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 6), with: .color(.accentColor), lineWidth: 2)
            }
        }
    }

    @ViewBuilder
    private func region(_ id: MetricID) -> some View {
        if let rect = ThermalMapGeometry.regions[id.rawValue], let m = metrics[id], let v = m.reading?.value.number {
            let title = Self.regionTitles[id] ?? m.descriptor.title
            let avg = id == "thermal.soc.max" ? metrics["thermal.soc.avg"]?.reading?.value.number : nil
            VStack(spacing: 0) {
                Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    if m.state != .normal { Image(systemName: m.state.symbolName).foregroundStyle(m.state.color) }
                    Text(KitText.value(v, m.descriptor)).monospacedDigit()
                }
                .font(.caption)
                if let avg, let ad = metrics["thermal.soc.avg"]?.descriptor {
                    Text("avg \(KitText.value(avg, ad))").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onTapGesture { onSelect(id) }
            .help("\(m.descriptor.title): \(KitText.value(v, m.descriptor))")
            .offset(x: rect.minX, y: rect.minY)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(KitText.spoken(v, m.descriptor) + (m.state == .normal ? "" : ", \(m.state.rawValue)"))
            .accessibilityAddTraits(selection == id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onSelect(id) }
        }
    }
}

/// The five thermal pressure levels with the current one highlighted (spec 4.8).
struct ThermalPressureLadder: View {
    var pressure: String?
    var systemState: String?
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let index = ThermalMapGeometry.pressureIndex(pressure)
        VStack(alignment: .leading, spacing: 0) {
            Text("Thermal pressure").font(.subheadline).foregroundStyle(.secondary)
            ForEach(Array(ThermalMapGeometry.pressureLevels.enumerated()), id: \.offset) { i, level in
                let current = i == index
                HStack(spacing: 6) {
                    Image(systemName: current ? ThermalMapGeometry.pressureState(i).symbolName : "circle")
                        .foregroundStyle(current ? ThermalMapGeometry.pressureState(i).color : Color.secondary.opacity(0.8))
                        .font(.caption)
                    Text(level).font(.callout).foregroundStyle(current ? .primary : .secondary)
                }
                .frame(height: 18)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(current ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(Color.clear),
                            in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
            }
            if let systemState {
                Text("System thermal state: \(systemState)").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            }
        }
        .heroSelectable(selected, spoken: "Thermal pressure, \(pressure ?? "unknown")\(systemState.map { ". System thermal state \($0)" } ?? "")",
                        onSelect: onSelect)
    }
}

/// The die sensors as a strip of tiles in the order delivered (spec 4.8), with a summary line
/// and, once two minutes are collected, a per-sensor trail (2 pt rows).
struct DieSensorStrip: View {
    var values: [Double]
    var range: ClosedRange<Double> = 20...110
    var trail: VectorTrail?
    var selected: Bool
    var onSelect: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Die sensors").font(.headline)
                Spacer()
                if let hovered, values.indices.contains(hovered) {
                    Text("Sensor \(hovered + 1) · \(String(format: "%.1f", values[hovered])) °C")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            FlowRow(spacing: 3, lineSpacing: 3) {
                ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(IntensityRamp.color(IntensityRamp.fraction(v, in: range), increasedContrast: contrast == .increased))
                        .frame(width: 18, height: 18)
                        .onHover { inside in hovered = inside ? i : (hovered == i ? nil : hovered) }
                        .help("Sensor \(i + 1) · \(String(format: "%.1f", v)) °C")
                }
            }
            if let summary = ThermalMapGeometry.sensorSummary(values) {
                Text(summary).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if let trail, trail.filledColumns >= 60 {
                CoreHeatmap(trail: trail, rows: HeatmapRows.make(map: nil, count: trail.rows), label: "Die sensor trail",
                            unit: .celsius, rowHeight: 2, showsAxis: true, showsValues: false)
                    .frame(maxHeight: 74)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeCard()
        .heroSelectable(selected, spoken: "Die sensors, \(ThermalMapGeometry.sensorSummary(values) ?? "no reading")",
                        cornerRadius: NativeMetrics.cardCornerRadius, inset: EdgeInsets(), onSelect: onSelect)
    }
}
