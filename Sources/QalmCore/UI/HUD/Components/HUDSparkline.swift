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

public extension HUDSparklineGeometry {
    /// Monotone cubic (Fritsch-Carlson) segments through `points`, which must be sorted by x:
    /// one `(c1, c2, end)` per segment after the first point. The curve never overshoots a real
    /// value: between two samples it stays within their y range, so a chart never invents a peak.
    static func monotoneSegments(_ points: [CGPoint]) -> [(c1: CGPoint, c2: CGPoint, end: CGPoint)] {
        let n = points.count
        guard n > 1 else { return [] }
        var h = [CGFloat](repeating: 0, count: n - 1)
        var d = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = points[i + 1].x - points[i].x
            d[i] = h[i] > 0 ? (points[i + 1].y - points[i].y) / h[i] : 0
        }
        var m = [CGFloat](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                if d[i - 1] * d[i] <= 0 {
                    m[i] = 0
                } else {
                    let w1 = 2 * h[i] + h[i - 1], w2 = h[i] + 2 * h[i - 1]
                    m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
                }
            }
        }
        return (0..<(n - 1)).map { i in
            let third = h[i] / 3
            return (c1: CGPoint(x: points[i].x + third, y: points[i].y + m[i] * third),
                    c2: CGPoint(x: points[i + 1].x - third, y: points[i + 1].y - m[i + 1] * third),
                    end: points[i + 1])
        }
    }

    /// The line through `points` as a monotone cubic path (a single point is an empty path).
    static func monotonePath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for s in monotoneSegments(points) { path.addCurve(to: s.end, control1: s.c1, control2: s.c2) }
        return path
    }
}

/// A `Canvas` line (1.5 pt, round joins, monotone cubic) with a fill from 12% at the line to 0 at
/// the bed, up to three horizontal hairlines, min and max captions, a 3 pt drop at the live end and
/// an optional second series (dusk, dashed 4-3). Redraws only when its input changes: no timers,
/// no `TimelineView`. One accessibility element. Increase Contrast removes the fill.
public struct HUDSparkline: View {
    public var samples: [MetricSample]
    public var secondary: [MetricSample]
    public var tint: HUDTint
    public var unit: MetricUnit
    public var fractionDigits: Int
    public var label: String
    @Environment(\.hudRendering) private var rendering

    public static var fillOpacity: Double { HUDMetrics.chartFillOpacity }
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
            .tracking(HUDFont.microTracking)
            .monospacedDigit()
            .foregroundStyle(HUDColor.textTertiary)
            .lineLimit(1)
            .fixedSize()
    }

    private func plot(range: ClosedRange<Double>?) -> some View {
        let primary = samples
        let second = secondary
        let color = tint.color
        let secondColor = HUDColor.dusk
        let a11y = rendering.accessibility
        let grid = HUDColor.divider(a11y)
        let fillOpacity = a11y.increaseContrast ? 0 : Self.fillOpacity
        return Canvas { context, size in
            let inset = Self.endPointRadius + 1
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            guard rect.width > 0, rect.height > 0 else { return }

            // At most three horizontal hairlines, no vertical grid.
            var rules = Path()
            for y in [rect.minY, rect.midY, rect.maxY] {
                rules.move(to: CGPoint(x: rect.minX, y: y))
                rules.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(rules, with: .color(grid), lineWidth: HUDMetrics.hairline)

            let domain = HUDSparklineGeometry.domain(primary, second)
            let p1 = HUDSparklineGeometry.points(samples: primary, in: rect, range: range, domain: domain)
            let p2 = HUDSparklineGeometry.points(samples: second, in: rect, range: range, domain: domain)
            let round = StrokeStyle(lineWidth: HUDMetrics.dataStroke, lineCap: .round, lineJoin: .round)

            if p2.count > 1 {
                context.stroke(HUDSparklineGeometry.monotonePath(p2), with: .color(secondColor),
                               style: StrokeStyle(lineWidth: HUDMetrics.dataStroke, lineCap: .round, lineJoin: .round,
                                                  dash: [4, 3]))
            }
            if p1.count > 1 {
                let line = HUDSparklineGeometry.monotonePath(p1)
                if fillOpacity > 0 {
                    var fill = line
                    fill.addLine(to: CGPoint(x: p1[p1.count - 1].x, y: rect.maxY))
                    fill.addLine(to: CGPoint(x: p1[0].x, y: rect.maxY))
                    fill.closeSubpath()
                    context.fill(fill, with: .linearGradient(
                        Gradient(colors: [color.opacity(fillOpacity), color.opacity(0)]),
                        startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                }
                context.stroke(line, with: .color(color), style: round)
            }
            if let end = p1.last {
                let dot = Path(ellipseIn: CGRect(x: end.x - Self.endPointRadius, y: end.y - Self.endPointRadius,
                                                 width: Self.endPointRadius * 2, height: Self.endPointRadius * 2))
                context.fill(dot, with: .color(color))
            }
        }
        .frame(minHeight: 24)
    }
}
