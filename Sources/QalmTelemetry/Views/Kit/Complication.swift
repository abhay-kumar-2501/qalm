import QalmCore
import SwiftUI

/// Pure geometry for `Complication` (spec 4.2): a 270° dial from 135° (bottom-left) clockwise.
enum ComplicationGeometry {
    static let startDegrees: Double = 135
    static let sweepDegrees: Double = 270

    /// The angle (degrees, clockwise from +x in a y-down view) of a 0…1 fraction.
    static func degrees(_ fraction: Double) -> Double {
        startDegrees + sweepDegrees * min(max(fraction.isFinite ? fraction : 0, 0), 1)
    }

    /// A point on a circle of `radius` around `center` at a fraction of the dial.
    static func point(_ fraction: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let a = degrees(fraction) * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(cos(a)), y: center.y + radius * CGFloat(sin(a)))
    }

    /// Graduations at 0, 25, 50, 75 and 100% of the range.
    static let graduations: [Double] = [0, 0.25, 0.5, 0.75, 1]
}

/// One reading of a complication, plain data.
struct ComplicationReading {
    var label: String
    var descriptor: MetricDescriptor?
    var value: Double?
    var samples: [MetricSample] = []
    /// Overrides the descriptor's range (thermal: 20…110).
    var range: ClosedRange<Double>? = nil
    var secondary: String? = nil

    var effectiveRange: ClosedRange<Double> {
        range ?? descriptor?.range ?? (descriptor?.unit == .percent ? 0...100 : 0...max(value ?? 1, 1))
    }
    var state: MetricState { value.flatMap { v in descriptor?.state(for: v) } ?? .normal }
    var fraction: Double? { value.flatMap { ScaleGeometry.fraction($0, in: effectiveRange) } }
    var witness: ClosedRange<Double>? { ScaleGeometry.witness(samples) }

    /// "18 percent, normal. Last 10 minutes 4 to 61 percent."
    var spokenValue: String {
        guard let descriptor, let value else { return "no reading" }
        var text = KitText.spoken(value, descriptor) + ", " + state.rawValue + "."
        if let w = witness {
            let unit = HUDAccessibilityText.spokenUnit(descriptor.unit)
            let lo = TelemetryFormat.value(w.lowerBound, unit: .none, fractionDigits: descriptor.fractionDigits)
            let hi = TelemetryFormat.value(w.upperBound, unit: .none, fractionDigits: descriptor.fractionDigits)
            text += " Last 10 minutes \(lo) to \(hi)\(unit.isEmpty ? "" : " " + unit)."
        }
        return text
    }
}

/// A watch-style complication tile (spec 4.2): a 104 pt dial with a 270° arc, graduations,
/// threshold ticks, witness dots at the 10-minute minimum and maximum, the value in the centre,
/// a sub-dial in the lower gap and a caption below. 148 pt tall.
struct Complication<SubDial: View>: View {
    var reading: ComplicationReading
    var selected: Bool
    var onSelect: () -> Void
    @ViewBuilder var subDial: SubDial

    @Environment(\.colorSchemeContrast) private var contrast

    static var dialSize: CGFloat { 104 }

    var body: some View {
        let descriptor = reading.descriptor
        let formatted = KitText.split(KitText.value(reading.value, descriptor, signed: false))
        CardChrome(selected: selected, spoken: "\(reading.label), \(reading.spokenValue)", onSelect: onSelect) {
            VStack(spacing: 2) {
                ZStack {
                    dial
                    VStack(spacing: 0) {
                        HStack(spacing: 2) {
                            if reading.state != .normal {
                                Image(systemName: reading.state.symbolName).font(.caption).foregroundStyle(reading.state.color)
                            }
                            Text(formatted.value)
                                .font(.title2.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(reading.state == .normal ? Color.primary : reading.state.color)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        Text(formatted.unit.isEmpty ? " " : formatted.unit)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 70)
                    .offset(y: -4)
                    subDial
                        .frame(width: 44, height: 14)
                        .offset(y: Self.dialSize / 2 - 12)
                }
                .frame(width: Self.dialSize, height: Self.dialSize)
                VStack(spacing: 0) {
                    Text(reading.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(reading.secondary ?? " ").font(.caption2).monospacedDigit().foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: TileHeight.complication - 2 * NativeMetrics.padding)
        }
    }

    private var dial: some View {
        let reading = reading
        let graduation = InstrumentInk.graduation(contrast)
        let thresholds = reading.descriptor.map(ScaleGeometry.thresholds) ?? []
        return Canvas { context, size in
            let lineWidth: CGFloat = 6
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 8
            func arc(_ from: Double, _ to: Double) -> Path {
                var p = Path()
                p.addArc(center: center, radius: radius, startAngle: .degrees(ComplicationGeometry.degrees(from)),
                         endAngle: .degrees(ComplicationGeometry.degrees(to)), clockwise: false)
                return p
            }
            context.stroke(arc(0, 1), with: .color(InstrumentInk.track), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            if let f = reading.fraction, f > 0 {
                context.stroke(arc(0, f), with: .color(metricColor(reading.state)),
                               style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
            for g in ComplicationGeometry.graduations {
                var p = Path()
                p.move(to: ComplicationGeometry.point(g, center: center, radius: radius + lineWidth / 2 + 1))
                p.addLine(to: ComplicationGeometry.point(g, center: center, radius: radius + lineWidth / 2 + 5))
                context.stroke(p, with: .color(graduation), lineWidth: 1)
            }
            for t in thresholds where t.state != .normal {
                guard let f = ScaleGeometry.fraction(t.value, in: reading.effectiveRange) else { continue }
                var p = Path()
                p.move(to: ComplicationGeometry.point(f, center: center, radius: radius + lineWidth / 2))
                p.addLine(to: ComplicationGeometry.point(f, center: center, radius: radius + lineWidth / 2 + 8))
                context.stroke(p, with: .color(t.state.color), lineWidth: 2)
            }
            if let w = reading.witness {
                for v in [w.lowerBound, w.upperBound] {
                    guard let f = ScaleGeometry.fraction(v, in: reading.effectiveRange) else { continue }
                    let p = ComplicationGeometry.point(f, center: center, radius: radius)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(.secondary))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Sub-dials

/// Ten thin bars, performance cores first (the CPU complication's sub-dial).
struct CoreColumnsMicro: View {
    var values: [Double]
    var clusterBreak: Int? = nil

    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let gap: CGFloat = 1, clusterGap: CGFloat = clusterBreak == nil ? 0 : 2
            let bar = max((size.width - gap * CGFloat(values.count - 1) - clusterGap) / CGFloat(values.count), 1)
            var x: CGFloat = 0
            for (i, v) in values.enumerated() {
                if let b = clusterBreak, i == b { x += clusterGap }
                let f = CGFloat(IntensityRamp.fraction(v, in: 0...100))
                context.fill(Path(CGRect(x: x, y: 0, width: bar, height: size.height)), with: .color(InstrumentInk.track))
                let h = max(size.height * f, f > 0 ? 1 : 0)
                context.fill(Path(CGRect(x: x, y: size.height - h, width: bar, height: h)), with: .color(.accentColor))
                x += bar + gap
            }
        }
        .accessibilityHidden(true)
    }
}

/// Two horizontal bars stacked (GPU renderer over tiler).
struct TwinBarsMicro: View {
    var top: Double?
    var bottom: Double?

    var body: some View {
        Canvas { context, size in
            let h = (size.height - 2) / 2
            for (i, v) in [top, bottom].enumerated() {
                let rect = CGRect(x: 0, y: CGFloat(i) * (h + 2), width: size.width, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: h / 2), with: .color(InstrumentInk.track))
                if let v, v.isFinite {
                    let w = size.width * CGFloat(IntensityRamp.fraction(v, in: 0...100))
                    context.fill(Path(roundedRect: CGRect(x: 0, y: rect.minY, width: max(w, h), height: h), cornerRadius: h / 2),
                                 with: .color(i == 0 ? Color.accentColor : Color.indigo))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A composition bar (memory: app, wired, compressed, cached, free) in series colours.
struct CompositionMicro: View {
    var parts: [Double]

    var body: some View {
        Canvas { context, size in
            let total = parts.filter { $0.isFinite && $0 > 0 }.reduce(0, +)
            let rect = CGRect(x: 0, y: size.height / 2 - 3, width: size.width, height: 6)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(InstrumentInk.track))
            guard total > 0 else { return }
            context.clip(to: Path(roundedRect: rect, cornerRadius: 3))
            var x: CGFloat = 0
            for (i, v) in parts.enumerated() where i < InstrumentInk.series.count {
                guard v.isFinite, v > 0 else { continue }
                let w = size.width * CGFloat(v / total)
                context.fill(Path(CGRect(x: x, y: rect.minY, width: w, height: rect.height)), with: .color(InstrumentInk.series[i]))
                x += w
            }
        }
        .accessibilityHidden(true)
    }
}
