import SwiftUI

/// Pure geometry and text for `HUDSparkline`, separated so tests can check it.
public enum HUDSparklineGeometry {
    /// The smallest and largest value across the given series, nil when there are no samples.
    public static func range(_ series: [MetricSample]...) -> ClosedRange<Double>? {
        let values = series.flatMap { $0.map(\.value) }.filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return nil }
        return lo...hi
    }

    /// The time span covered by the given series, nil when there are no samples.
    public static func domain(_ series: [MetricSample]...) -> ClosedRange<Date>? {
        let dates = series.flatMap { $0.map(\.date) }
        guard let lo = dates.min(), let hi = dates.max() else { return nil }
        return lo...hi
    }

    /// Plot points for `samples` inside `rect`. x follows the sample dates across `domain`
    /// (default: the samples' own span; samples spread evenly when all dates are equal); y maps
    /// `range` to the rect's bottom...top (default: the samples' own min...max).
    /// Empty input gives no points; a single sample sits on the right edge; a flat series (or
    /// a zero-height range) runs along the vertical middle. Non-finite samples are skipped.
    public static func points(samples: [MetricSample], in rect: CGRect, range: ClosedRange<Double>? = nil,
                              domain: ClosedRange<Date>? = nil) -> [CGPoint] {
        let usable = samples.filter { $0.value.isFinite }
        guard !usable.isEmpty else { return [] }
        let range = range ?? self.range(usable)!
        let domain = domain ?? self.domain(usable)!
        let span = range.upperBound - range.lowerBound
        let timeSpan = domain.upperBound.timeIntervalSince(domain.lowerBound)

        func y(_ value: Double) -> CGFloat {
            guard span > 0 else { return rect.midY }
            let t = min(max((value - range.lowerBound) / span, 0), 1)
            return rect.maxY - CGFloat(t) * rect.height
        }
        func x(_ index: Int, _ sample: MetricSample) -> CGFloat {
            if timeSpan > 0 {
                let t = min(max(sample.date.timeIntervalSince(domain.lowerBound) / timeSpan, 0), 1)
                return rect.minX + CGFloat(t) * rect.width
            }
            guard usable.count > 1 else { return rect.maxX }
            return rect.minX + CGFloat(index) / CGFloat(usable.count - 1) * rect.width
        }
        return usable.enumerated().map { CGPoint(x: x($0.offset, $0.element), y: y($0.element.value)) }
    }

    /// "last 10 minutes: minimum 29.8, maximum 33.1" (or "no data").
    public static func summary(samples: [MetricSample], fractionDigits: Int = 1) -> String {
        guard let range = range(samples), let domain = domain(samples) else { return "no data" }
        let span = spanPhrase(domain.upperBound.timeIntervalSince(domain.lowerBound))
        let lo = HUDFormat.fixed(range.lowerBound, digits: max(0, fractionDigits))
        let hi = HUDFormat.fixed(range.upperBound, digits: max(0, fractionDigits))
        return "\(span): minimum \(lo), maximum \(hi)"
    }

    /// "last 10 minutes", "last 45 seconds", "last 2 hours"; a single sample is "latest reading".
    public static func spanPhrase(_ seconds: TimeInterval) -> String {
        guard seconds >= 1 else { return "latest reading" }
        func plural(_ n: Int, _ unit: String) -> String { "last \(n) \(unit)\(n == 1 ? "" : "s")" }
        if seconds < 60 { return plural(Int(seconds.rounded()), "second") }
        if seconds < 3600 { return plural(Int((seconds / 60).rounded()), "minute") }
        return plural(Int((seconds / 3600).rounded()), "hour")
    }
}

/// A `Canvas` line (2 pt) with a 0.12-opacity gradient below it, min and max captions, a glowing
/// end-point and an optional second series (always dashed, caution colour). Redraws only when its input
/// changes: no timers, no `TimelineView`. One accessibility element.
public struct HUDSparkline: View {
    public var samples: [MetricSample]
    public var secondary: [MetricSample]
    public var tint: HUDTint
    public var unit: MetricUnit
    public var fractionDigits: Int
    public var label: String
    @Environment(\.hudRendering) private var rendering

    public static let fillOpacity: Double = 0.12
    public static let endPointRadius: CGFloat = 3

    public init(samples: [MetricSample], secondary: [MetricSample] = [], tint: HUDTint = .accent,
                unit: MetricUnit = .none, fractionDigits: Int = 1, label: String = "Trend") {
        self.samples = samples
        self.secondary = secondary
        self.tint = tint
        self.unit = unit
        self.fractionDigits = fractionDigits
        self.label = label
    }

    public var body: some View {
        let range = HUDSparklineGeometry.range(samples, secondary)
        HStack(spacing: 4) {
            VStack(alignment: .trailing) {
                caption(range?.upperBound)
                Spacer(minLength: 0)
                caption(range?.lowerBound)
            }
            plot(range: range)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(HUDSparklineGeometry.summary(samples: samples, fractionDigits: fractionDigits))
    }

    private func caption(_ value: Double?) -> some View {
        Text(value.map { HUDFormat.value($0, unit: unit, fractionDigits: fractionDigits) } ?? "--")
            .font(HUDFont.micro)
            .monospacedDigit()
            .foregroundStyle(HUDColor.textTertiary)
            .lineLimit(1)
            .fixedSize()
    }

    private func plot(range: ClosedRange<Double>?) -> some View {
        let primary = samples
        let second = secondary
        let color = tint.color
        let glows = rendering.showsGlow
        let tintForGlow = tint
        return Canvas { context, size in
            let inset = Self.endPointRadius + 1
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            guard rect.width > 0, rect.height > 0 else { return }
            let domain = HUDSparklineGeometry.domain(primary, second)
            let p1 = HUDSparklineGeometry.points(samples: primary, in: rect, range: range, domain: domain)
            let p2 = HUDSparklineGeometry.points(samples: second, in: rect, range: range, domain: domain)

            if p2.count > 1 {
                var line = Path()
                line.addLines(p2)
                context.stroke(line, with: .color(HUDColor.caution),
                               style: StrokeStyle(lineWidth: HUDMetrics.dataStroke, lineCap: .round, lineJoin: .round,
                                                  dash: [4, 3]))
            }
            if p1.count > 1 {
                var fill = Path()
                fill.addLines(p1)
                fill.addLine(to: CGPoint(x: p1[p1.count - 1].x, y: rect.maxY))
                fill.addLine(to: CGPoint(x: p1[0].x, y: rect.maxY))
                fill.closeSubpath()
                context.fill(fill, with: .linearGradient(
                    Gradient(colors: [color.opacity(Self.fillOpacity), color.opacity(0)]),
                    startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                var line = Path()
                line.addLines(p1)
                context.stroke(line, with: .color(color),
                               style: StrokeStyle(lineWidth: HUDMetrics.dataStroke, lineCap: .round, lineJoin: .round))
            }
            if let end = p1.last {
                let dot = Path(ellipseIn: CGRect(x: end.x - Self.endPointRadius, y: end.y - Self.endPointRadius,
                                                 width: Self.endPointRadius * 2, height: Self.endPointRadius * 2))
                context.drawLayer { layer in
                    if glows {
                        layer.addFilter(.shadow(color: tintForGlow.color.opacity(HUDMetrics.glowOpacity),
                                                radius: HUDMetrics.glowRadius))
                    }
                    layer.fill(dot, with: .color(color))
                }
            }
        }
        .frame(minHeight: 24)
    }
}
