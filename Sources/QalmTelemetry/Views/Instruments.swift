import QalmCore
import SwiftUI

// Calm instruments for the dashboard (spec 7.2). The spec's "attitude indicator" is a neutral
// balance gauge and its "annunciator" a quiet status grid. Colours, fonts and durations come
// from the HUD tokens only.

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

/// A centred level: charging fills to the right, discharging to the left. The calm stand-in for an
/// attitude indicator (BRAND.md 10.8 levels): one continuous capsule on an `inset` bed, filled in
/// the accent either way (the direction is a word, not a state colour), a hairline at zero.
struct BalanceGauge: View {
    var value: Double
    var halfRange: Double
    var unit: MetricUnit
    var positiveWord: String
    var negativeWord: String
    var fractionDigits: Int
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        let span = BalanceGeometry.span(value: value, halfRange: halfRange)
        VStack(spacing: 6) {
            Canvas { context, size in
                let h = HUDBarGauge.height
                let y = (size.height - h) / 2
                let track = CGRect(x: 0, y: y, width: size.width, height: h)
                context.fill(Path(roundedRect: track, cornerRadius: h / 2), with: .color(HUDColor.inset))
                if a11y.increaseContrast {
                    context.stroke(Path(roundedRect: track, cornerRadius: h / 2), with: .color(HUDColor.hcLine),
                                   lineWidth: HUDMetrics.hairline)
                }
                let width = size.width * (span.end - span.start)
                if width > 0 {
                    let fill = CGRect(x: size.width * span.start, y: y, width: max(width, h), height: h)
                    context.fill(Path(roundedRect: fill, cornerRadius: h / 2), with: .color(HUDColor.accent))
                }
                var mid = Path()
                mid.move(to: CGPoint(x: size.width / 2, y: y - 4))
                mid.addLine(to: CGPoint(x: size.width / 2, y: y + h + 4))
                context.stroke(mid, with: .color(HUDColor.line(a11y)), style: StrokeStyle(lineWidth: HUDMetrics.hairline, lineCap: .round))
            }
            .frame(height: 20)
            HStack {
                Text(HUDFormat.value(-halfRange, unit: unit, fractionDigits: 0))
                Spacer()
                Text(value >= 0 ? positiveWord : negativeWord).foregroundStyle(HUDColor.textSecondary)
                Spacer()
                Text(HUDFormat.value(halfRange, unit: unit, fractionDigits: 0))
            }
            .font(HUDFont.micro)
            .monospacedDigit()
            .foregroundStyle(HUDColor.textTertiary)
        }
        .animation(HUDMotion.resolved(.sweep, for: a11y), value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power balance")
        .accessibilityValue("\(HUDFormat.value(value, unit: unit, fractionDigits: fractionDigits, signed: true)), \(value >= 0 ? positiveWord : negativeWord)")
    }
}

/// The annunciator as a calm grid of status lights (BRAND.md 10.8): a hollow ring is off, a drop
/// is on, a drop with one ring is caution, with two rings warning, so state never rests on colour.
/// The ▲ ✕ glyph is added only with Differentiate Without Colour; VoiceOver reads the state word.
struct StatusGrid: View {
    var lamps: [AnnunciatorLamp]
    @Environment(\.hudRendering) private var rendering

    static func light(_ lamp: AnnunciatorLamp) -> HUDStatusLight {
        guard let level = lamp.level else { return HUDStatusLight(lit: false, size: 12) }
        switch level {
        case .normal: return HUDStatusLight(rings: 0, tint: .accent, size: 12)
        case .caution, .warning: return HUDStatusLight(state: level, size: 12)
        }
    }

    var body: some View {
        let a11y = rendering.accessibility
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(lamps) { lamp in
                HStack(spacing: 6) {
                    Self.light(lamp)
                    if a11y.differentiateWithoutColor, lamp.isLit, let glyph = lamp.level?.glyph {
                        Text(glyph).font(HUDFont.micro).foregroundStyle(HUDColor.state(lamp.level ?? .normal))
                    }
                    Text(lamp.label)
                        .font(HUDFont.label).tracking(HUDFont.labelTracking)
                        .foregroundStyle(lamp.isLit ? HUDColor.textPrimary : HUDColor.textTertiary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(lamp.label.capitalized), \(lamp.level.map { $0 == .normal ? "on" : $0.word } ?? "off")")
            }
        }
        .animation(HUDMotion.resolved(.value, for: a11y), value: lamps)
    }
}

/// The parts of a whole (memory: app, wired, compressed, cached, free) as one continuous capsule
/// on an `inset` bed (BRAND.md 10.8: no segmented bars). Parts are told apart by the series
/// colours in their fixed order and by the legend; a part without a colour shows as bed (free).
struct SegmentedBar: View {
    struct Part: Identifiable, Equatable {
        var id: String
        var label: String
        var value: Double
        /// nil draws no fill: the part shows as the bed (free space).
        var color: Color?
    }
    var parts: [Part]
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        let total = max(parts.map(\.value).filter { $0.isFinite && $0 > 0 }.reduce(0, +), 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        Rectangle().fill(part.color ?? Color.clear)
                            .frame(width: max(proxy.size.width * CGFloat(max(part.value, 0) / total), 0))
                    }
                    Spacer(minLength: 0)
                }
                .background(HUDColor.inset)
                .clipShape(Capsule())
                .overlay { if a11y.increaseContrast { Capsule().strokeBorder(HUDColor.hcLine, lineWidth: HUDMetrics.hairline) } }
            }
            .frame(height: HUDBarGauge.height)
            HStack(spacing: 10) {
                ForEach(parts) { part in
                    HStack(spacing: 4) {
                        Circle().fill(part.color ?? HUDColor.inset)
                            .overlay(Circle().strokeBorder(part.color == nil ? HUDColor.line(a11y) : Color.clear, lineWidth: HUDMetrics.hairline))
                            .frame(width: 6, height: 6)
                        Text(part.label).font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                    }
                }
            }
        }
        .animation(HUDMotion.resolved(.value, for: a11y), value: parts)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.map { "\($0.label) \(Int($0.value.rounded()))" }.joined(separator: ", "))
    }
}

/// Reeds: one soft, round-capped stem per element of a vector reading (per-core load, cell
/// voltages), rising from a hairline bed.
struct VectorBars: View {
    var values: [Double]
    var range: ClosedRange<Double>?
    var tint: HUDTint = .accent
    @Environment(\.hudRendering) private var rendering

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
        let a11y = rendering.accessibility
        let heights = Self.heights(values, range: range)
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                    Capsule().fill(tint.color).frame(maxWidth: 6).frame(height: max(proxy.size.height * CGFloat(h), 2))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(alignment: .bottom) { Capsule().fill(HUDColor.divider(a11y)).frame(height: HUDMetrics.hairline) }
        }
        .frame(height: 36)
        .animation(HUDMotion.resolved(.value, for: a11y), value: values)
        .accessibilityHidden(true)
    }
}
