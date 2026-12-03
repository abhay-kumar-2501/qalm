import QalmCore
import SwiftUI

/// What the power-flow diagram draws: plain values, built by the page from the metric models.
struct PowerFlowData: Equatable {
    var readings = PowerFlowGeometry.Readings()
    var adapterLoss: Double?
    var adapterWatts: Double?
    var adapterName: String?
    var adapterContract: String?
    var onAC = false
    var batteryPercent: Double?
    /// "Charging", "On battery", "Full" or the not-charging reason.
    var batteryWord: String?
    var timeRemaining: Double?
    /// Battery temperature state; tints only the battery node's value.
    var batteryState: MetricState = .normal
    /// The ceiling step (watts) for the ribbon widths.
    var ceiling: Double = 35
    /// The date of the latest `power.systemLoad` reading: the chevrons step once per new date.
    var pulse: Date?

    /// Spoken summary built from the parts present (spec 4.1 accessibility).
    var spokenSummary: String {
        func w(_ v: Double, _ digits: Int = 1) -> String { TelemetryFormat.value(v, unit: .none, fractionDigits: digits) }
        var parts: [String] = []
        if onAC, let input = readings.systemIn { parts.append("Adapter \(w(input)) watts in.") }
        else if !onAC { parts.append("Adapter not connected.") }
        if let b = readings.battery {
            let pct = batteryPercent.map { ", \(Int($0.rounded())) percent" } ?? ""
            if b > PowerFlowGeometry.minimumWatts { parts.append("Battery charging at \(w(b)) watts\(pct).") }
            else if b < -PowerFlowGeometry.minimumWatts { parts.append("Battery discharging at \(w(-b)) watts\(pct).") }
            else { parts.append("Battery idle\(pct).") }
        } else if let p = batteryPercent {
            parts.append("Battery \(Int(p.rounded())) percent.")
        }
        if let load = readings.systemLoad {
            var text = "System using \(w(load)) watts"
            if !readings.rails.isEmpty {
                text += ": " + readings.rails.map { "\($0.label) \(w($0.watts))" }.joined(separator: ", ")
            }
            parts.append(text + ".")
        }
        return parts.joined(separator: " ")
    }
}

/// The power path as a width-proportional flow diagram (spec 4.1): adapter → junction →
/// system, junction ↔ battery, system → SoC rails and the derived rest of system. Ribbons are
/// filled shapes with cubic sides, drawn in one `Canvas`; a zero flow is a dashed hairline so the
/// topology is always visible. Three chevrons per active link step one pitch per sample.
///
/// Nodes, links and rail rows are hit targets that select their metric. VoiceOver reads one
/// summary and exposes each part as a button.
struct PowerFlowDiagram: View {
    var data: PowerFlowData
    var selection: MetricID?
    var onSelect: (MetricID) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.instrumentMotion) private var motion
    @State private var phase: CGFloat = 0

    static let chevronPitch: CGFloat = 14

    private var rows: [RowItem] {
        var items = data.readings.rails.map { RowItem(id: $0.id, label: $0.label, watts: $0.watts, range: $0.range, derived: false) }
        if !items.isEmpty, let rest = PowerFlowGeometry.flows(data.readings).rest {
            items.append(RowItem(id: "power.systemLoad", label: "Rest of system", watts: rest, range: 0...data.ceiling, derived: true))
        }
        return items
    }

    struct RowItem: Identifiable {
        var id: MetricID
        var label: String
        var watts: Double
        var range: ClosedRange<Double>
        var derived: Bool
        var key: String { derived ? "rest" : id.rawValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let rows = self.rows
            let layout = PowerFlowGeometry.layout(width: width, rowCount: rows.count)
            let widths = PowerFlowGeometry.widths(readings: data.readings, ceiling: data.ceiling)
            let flows = PowerFlowGeometry.flows(data.readings)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawLinks(&context, layout: layout, widths: widths, rows: rows)
                    drawNodes(&context, layout: layout)
                }
                .accessibilityHidden(true)
                chevrons(layout: layout, widths: widths, flows: flows)
                    .accessibilityHidden(true)
                labels(layout: layout, flows: flows, rows: rows)
                    .accessibilityHidden(true)
                hitTargets(layout: layout, rows: rows)
            }
        }
        .frame(height: PowerFlowGeometry.height)
        .onChange(of: data.pulse) { _, _ in step() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Power flow")
        .accessibilityValue(data.spokenSummary)
    }

    // MARK: Motion

    private func step() {
        let flowing = max(PowerFlowGeometry.flows(data.readings).adapterToJunction,
                          PowerFlowGeometry.flows(data.readings).junctionToSystem)
        guard !reduceMotion, motion.allowsFlow, flowing > PowerFlowGeometry.chevronWatts else { return }
        withAnimation(Instrument.flowStep) {
            phase = Self.chevronPitch
        } completion: {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { phase = 0 }
        }
    }

    // MARK: Drawing

    private var ribbonColor: Color { Color.accentColor.opacity(contrast == .increased ? 0.8 : 0.55) }

    private func hRibbon(x0: CGFloat, top0: CGFloat, bottom0: CGFloat, x1: CGFloat, top1: CGFloat, bottom1: CGFloat) -> Path {
        let cx = PowerFlowGeometry.ribbonControlX(x0, x1)
        var p = Path()
        p.move(to: CGPoint(x: x0, y: top0))
        p.addCurve(to: CGPoint(x: x1, y: top1), control1: CGPoint(x: cx, y: top0), control2: CGPoint(x: cx, y: top1))
        p.addLine(to: CGPoint(x: x1, y: bottom1))
        p.addCurve(to: CGPoint(x: x0, y: bottom0), control1: CGPoint(x: cx, y: bottom1), control2: CGPoint(x: cx, y: bottom0))
        p.closeSubpath()
        return p
    }

    private func hairline(_ from: CGPoint, _ to: CGPoint, in context: inout GraphicsContext) {
        var p = Path()
        p.move(to: from)
        p.addLine(to: to)
        context.stroke(p, with: .color(InstrumentInk.track), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
    }

    private func drawLinks(_ context: inout GraphicsContext, layout: PowerFlowGeometry.Layout,
                           widths: PowerFlowGeometry.Widths, rows: [RowItem]) {
        let y = PowerFlowGeometry.Layout.flowY
        let jr = PowerFlowGeometry.Layout.junctionDiameter / 2
        let j = layout.junction
        // Adapter → junction.
        if widths.adapterToJunction > 0 {
            let w = widths.adapterToJunction
            context.fill(Path(CGRect(x: layout.adapter.maxX, y: y - w / 2, width: j.x - layout.adapter.maxX, height: w)),
                         with: .color(ribbonColor))
        } else {
            hairline(CGPoint(x: layout.adapter.maxX, y: y), CGPoint(x: j.x - jr, y: y), in: &context)
        }
        // Junction → system.
        if widths.junctionToSystem > 0 {
            let w = widths.junctionToSystem
            context.fill(Path(CGRect(x: j.x, y: y - w / 2, width: layout.system.minX - j.x, height: w)), with: .color(ribbonColor))
        } else {
            hairline(CGPoint(x: j.x + jr, y: y), CGPoint(x: layout.system.minX, y: y), in: &context)
        }
        // Junction ↕ battery.
        let vertical = max(widths.junctionToBattery, widths.batteryToJunction)
        if vertical > 0 {
            context.fill(Path(CGRect(x: j.x - vertical / 2, y: y, width: vertical, height: layout.battery.minY - y)),
                         with: .color(ribbonColor))
        } else {
            hairline(CGPoint(x: j.x, y: y + jr), CGPoint(x: j.x, y: layout.battery.minY), in: &context)
        }
        // System → rails, stacked on the system node's right edge.
        guard !rows.isEmpty else { return }
        let railWidths = widths.rails + (rows.count > widths.rails.count ? [widths.rest] : [])
        let stack = PowerFlowGeometry.stack(railWidths, center: layout.system.midY)
        for (i, row) in rows.enumerated() where i < stack.count {
            let w = railWidths[i]
            let x0 = layout.system.maxX, x1 = row.frame(in: layout, index: i).minX
            let cy = layout.rows[i].midY
            if w > 0 {
                let path = hRibbon(x0: x0, top0: stack[i].top, bottom0: stack[i].bottom, x1: x1, top1: cy - w / 2, bottom1: cy + w / 2)
                context.fill(path, with: .color(row.derived ? Color.secondary.opacity(0.35) : ribbonColor))
            } else {
                var p = Path()
                p.move(to: CGPoint(x: x0, y: stack[i].top))
                p.addCurve(to: CGPoint(x: x1, y: cy), control1: CGPoint(x: (x0 + x1) / 2, y: stack[i].top),
                           control2: CGPoint(x: (x0 + x1) / 2, y: cy))
                context.stroke(p, with: .color(InstrumentInk.track), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
        }
    }

    private func drawNodes(_ context: inout GraphicsContext, layout: PowerFlowGeometry.Layout) {
        let fill = Color.primary.opacity(contrast == .increased ? 0.14 : 0.07)
        let stroke = Color(nsColor: .separatorColor)
        for (rect, id) in [(layout.adapter, MetricID("power.systemIn")), (layout.battery, "battery.percent"),
                           (layout.system, "power.systemLoad")] {
            let shape = Path(roundedRect: rect, cornerRadius: 8, style: .continuous)
            context.fill(shape, with: .color(fill))
            if contrast == .increased { context.stroke(shape, with: .color(stroke), lineWidth: 1) }
            if selection == id { context.stroke(shape, with: .color(.accentColor), lineWidth: 2) }
        }
        // Loss stub: a dashed hairline from the adapter's top edge.
        if data.adapterLoss != nil {
            var p = Path()
            p.move(to: CGPoint(x: layout.adapter.midX, y: layout.adapter.minY))
            p.addLine(to: CGPoint(x: layout.adapter.midX, y: layout.adapter.minY - 20))
            context.stroke(p, with: .color(InstrumentInk.graduation(contrast)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
        // Junction.
        let j = layout.junction, d = PowerFlowGeometry.Layout.junctionDiameter
        let circle = Path(ellipseIn: CGRect(x: j.x - d / 2, y: j.y - d / 2, width: d, height: d))
        context.fill(circle, with: .color(Color(nsColor: .windowBackgroundColor)))
        context.stroke(circle, with: .color(.secondary), lineWidth: 1)
        var plus = Path()
        plus.move(to: CGPoint(x: j.x - 3.5, y: j.y)); plus.addLine(to: CGPoint(x: j.x + 3.5, y: j.y))
        plus.move(to: CGPoint(x: j.x, y: j.y - 3.5)); plus.addLine(to: CGPoint(x: j.x, y: j.y + 3.5))
        context.stroke(plus, with: .color(.secondary), lineWidth: 1)
        // Rail selection.
        for (i, rect) in layout.rows.enumerated() where i < rows.count && selection == rows[i].id && !rows[i].derived {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -2, dy: -1), cornerRadius: 5), with: .color(.accentColor), lineWidth: 2)
        }
    }

    // MARK: Chevrons

    @ViewBuilder
    private func chevrons(layout: PowerFlowGeometry.Layout, widths: PowerFlowGeometry.Widths,
                          flows: PowerFlowGeometry.Flows) -> some View {
        let y = PowerFlowGeometry.Layout.flowY
        let j = layout.junction
        let show = !reduceMotion
        if show, flows.adapterToJunction > PowerFlowGeometry.chevronWatts, widths.adapterToJunction >= 6 {
            chevronRun(from: CGPoint(x: layout.adapter.maxX + 6, y: y), length: j.x - layout.adapter.maxX - 20, angle: 0)
        }
        if show, flows.junctionToSystem > PowerFlowGeometry.chevronWatts, widths.junctionToSystem >= 6 {
            chevronRun(from: CGPoint(x: j.x + 12, y: y), length: layout.system.minX - j.x - 26, angle: 0)
        }
        if show, flows.junctionToBattery > PowerFlowGeometry.chevronWatts, widths.junctionToBattery >= 6 {
            chevronRun(from: CGPoint(x: j.x, y: y + 12), length: layout.battery.minY - y - 26, angle: 90)
        }
        if show, flows.batteryToJunction > PowerFlowGeometry.chevronWatts, widths.batteryToJunction >= 6 {
            chevronRun(from: CGPoint(x: j.x, y: layout.battery.minY - 6), length: layout.battery.minY - y - 26, angle: -90)
        }
    }

    /// Three glyphs 14 pt apart along a link, offset by the animated phase.
    private func chevronRun(from start: CGPoint, length: CGFloat, angle: Double) -> some View {
        let count = max(min(3, Int(length / Self.chevronPitch)), 0)
        let radians = angle * .pi / 180
        let dx = CGFloat(cos(radians)), dy = CGFloat(sin(radians))
        return ForEach(0..<count, id: \.self) { k in
            let distance = CGFloat(k) * Self.chevronPitch + phase
            Image(systemName: "chevron.compact.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .rotationEffect(.degrees(angle))
                .position(x: start.x + dx * distance, y: start.y + dy * distance)
        }
    }

    // MARK: Text

    private func watts(_ v: Double?, digits: Int = 1, signed: Bool = false) -> String {
        guard let v else { return "--" }
        return TelemetryFormat.value(v, unit: .watts, fractionDigits: digits, signed: signed)
    }

    @ViewBuilder
    private func labels(layout: PowerFlowGeometry.Layout, flows: PowerFlowGeometry.Flows, rows: [RowItem]) -> some View {
        let y = PowerFlowGeometry.Layout.flowY
        let j = layout.junction
        // Adapter node.
        VStack(spacing: 2) {
            Image(systemName: data.onAC ? "powerplug.fill" : "powerplug")
                .font(.title3).foregroundStyle(.secondary).opacity(data.onAC ? 1 : 0.4)
            if data.onAC {
                Text(data.adapterName ?? (data.adapterWatts.map { "\(Int($0.rounded())) W adapter" } ?? "Adapter"))
                    .font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
                if let contract = data.adapterContract {
                    Text(contract).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            } else {
                Text("Not connected").font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: layout.adapter.width - 8)
        .minimumScaleFactor(0.7)
        .position(x: layout.adapter.midX, y: layout.adapter.midY)
        // Adapter loss.
        if let loss = data.adapterLoss {
            Text("Adapter loss \(watts(loss, digits: 2))")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .position(x: max(layout.adapter.midX, 60), y: layout.adapter.minY - 28)
        }
        // Link values.
        if data.onAC, let input = data.readings.systemIn {
            Text(watts(input)).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .position(x: (layout.adapter.maxX + j.x) / 2, y: y - 18 - PowerFlowGeometry.width(input, ceiling: data.ceiling) / 2)
        }
        if flows.junctionToSystem > PowerFlowGeometry.minimumWatts {
            Text(watts(flows.junctionToSystem)).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .position(x: (j.x + layout.system.minX) / 2,
                          y: y - 18 - PowerFlowGeometry.width(flows.junctionToSystem, ceiling: data.ceiling) / 2)
        }
        if let b = data.readings.battery, abs(b) > PowerFlowGeometry.minimumWatts {
            HStack(spacing: 2) {
                Text(watts(abs(b)))
                Image(systemName: b > 0 ? "chevron.down" : "chevron.up").font(.caption2)
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            .position(x: j.x + PowerFlowGeometry.width(abs(b), ceiling: data.ceiling) / 2 + 30, y: (y + layout.battery.minY) / 2)
        }
        // Battery node.
        VStack(spacing: 1) {
            HStack(spacing: 4) {
                BatteryGlyph(fraction: (data.batteryPercent ?? 0) / 100)
                    .frame(width: 22, height: 11)
                Text(data.batteryPercent.map { "\(Int($0.rounded()))%" } ?? "--")
                    .font(.title2.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(data.batteryState == .normal ? Color.primary : data.batteryState.color)
            }
            if let word = data.batteryWord {
                Text(word).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let t = data.timeRemaining, t > 0 {
                Text(Self.duration(t)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .frame(width: layout.battery.width - 6)
        .minimumScaleFactor(0.7)
        .position(x: layout.battery.midX, y: layout.battery.midY)
        // System node.
        VStack(spacing: 0) {
            Image(systemName: "laptopcomputer").font(.title3).foregroundStyle(.secondary)
            let parts = KitText.split(watts(data.readings.systemLoad, digits: 2))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.value).font(.title.weight(.semibold)).monospacedDigit()
                Text(parts.unit).font(.body).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .frame(width: layout.system.width - 4)
        .minimumScaleFactor(0.5)
        .position(x: layout.system.midX, y: layout.system.midY)
        // Rail rows.
        ForEach(Array(rows.enumerated()), id: \.element.key) { i, row in
            let rect = layout.rows[i]
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(row.label).font(.caption).foregroundStyle(row.derived ? .secondary : .primary).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    Text((row.derived ? "≈ " : "") + watts(row.watts, digits: 2))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    StepLevel(fraction: IntensityRamp.fraction(row.watts, in: row.range),
                              color: row.derived ? .secondary : .accentColor)
                        .frame(width: 24, height: 6)
                }
                if row.derived {
                    Text("SSD, radios, backlight · derived").font(.caption2).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(.leading, 6)
            .frame(width: rect.width, alignment: .leading)
            .position(x: rect.midX, y: rect.midY + (row.derived ? 4 : 0))
        }
        // Scale.
        Text("Scale \(Int(data.ceiling)) W").font(.caption).foregroundStyle(.secondary).fixedSize()
            .position(x: 34, y: PowerFlowGeometry.height - 6)
    }

    /// "1 h 12 min", "38 min".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    // MARK: Hit targets

    @ViewBuilder
    private func hitTargets(layout: PowerFlowGeometry.Layout, rows: [RowItem]) -> some View {
        target(layout.adapter, id: "power.systemIn", label: "Adapter",
               value: data.onAC ? watts(data.readings.systemIn) : "Not connected")
        target(layout.battery, id: "battery.percent", label: "Battery",
               value: [data.batteryPercent.map { "\(Int($0.rounded())) percent" }, data.batteryWord].compactMap { $0 }.joined(separator: ", "))
        target(CGRect(x: layout.junction.x - 10, y: PowerFlowGeometry.Layout.flowY + 10, width: 20,
                      height: max(layout.battery.minY - PowerFlowGeometry.Layout.flowY - 20, 4)),
               id: "battery.power", label: "Battery power", value: watts(data.readings.battery, signed: true))
        target(layout.system, id: "power.systemLoad", label: "System power", value: watts(data.readings.systemLoad, digits: 2))
        if data.adapterLoss != nil {
            target(CGRect(x: 0, y: layout.adapter.minY - 38, width: max(layout.adapter.width, 120), height: 20),
                   id: "power.adapterLoss", label: "Adapter loss", value: watts(data.adapterLoss, digits: 2))
        }
        ForEach(Array(rows.enumerated()), id: \.element.key) { i, row in
            if !row.derived {
                target(layout.rows[i], id: row.id, label: row.label, value: watts(row.watts, digits: 2))
            }
        }
    }

    private func target(_ rect: CGRect, id: MetricID, label: String, value: String) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .position(x: rect.midX, y: rect.midY)
            .onTapGesture { onSelect(id) }
            .help("\(label): \(value)")
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityAddTraits(selection == id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onSelect(id) }
    }
}

private extension PowerFlowDiagram.RowItem {
    func frame(in layout: PowerFlowGeometry.Layout, index: Int) -> CGRect { layout.rows[index] }
}

/// A 4-segment battery outline filled to a fraction.
struct BatteryGlyph: View {
    var fraction: Double

    var body: some View {
        Canvas { context, size in
            let body = CGRect(x: 0.5, y: 0.5, width: size.width - 3, height: size.height - 1)
            context.stroke(Path(roundedRect: body, cornerRadius: 2), with: .color(.secondary), lineWidth: 1)
            context.fill(Path(CGRect(x: body.maxX + 0.5, y: size.height * 0.3, width: 1.5, height: size.height * 0.4)),
                         with: .color(.secondary))
            let inner = body.insetBy(dx: 1.5, dy: 1.5)
            let gap: CGFloat = 1
            let seg = (inner.width - 3 * gap) / 4
            let lit = StepLevel.filled(fraction, steps: 4)
            for i in 0..<4 {
                let rect = CGRect(x: inner.minX + CGFloat(i) * (seg + gap), y: inner.minY, width: seg, height: inner.height)
                context.fill(Path(rect), with: .color(i < lit ? Color.accentColor : Color.clear))
            }
        }
        .accessibilityHidden(true)
    }
}
