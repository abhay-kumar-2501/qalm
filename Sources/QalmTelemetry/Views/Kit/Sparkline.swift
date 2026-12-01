import QalmCore
import SwiftUI

/// Pure geometry for `Sparkline` (spec 4.4): time mapping on a fixed window, value domain, gap
/// splitting and a monotone cubic path that never invents a peak.
public enum SparklineGeometry {
    /// The typical spacing of a series: the median gap between consecutive samples; nil with
    /// fewer than two samples.
    public static func period(_ samples: [MetricSample]) -> TimeInterval? {
        guard samples.count > 1 else { return nil }
        var gaps: [TimeInterval] = []
        gaps.reserveCapacity(samples.count - 1)
        for i in 1..<samples.count {
            let d = samples[i].date.timeIntervalSince(samples[i - 1].date)
            if d > 0 { gaps.append(d) }
        }
        guard !gaps.isEmpty else { return nil }
        gaps.sort()
        return gaps[gaps.count / 2]
    }

    /// Runs of finite samples. A run breaks at a non-finite value and wherever two samples are
    /// more than `gapFactor` sample periods apart (a gap in samples is a gap in the line).
    public static func segments(_ samples: [MetricSample], gapFactor: Double = 3) -> [[MetricSample]] {
        let limit = period(samples).map { $0 * gapFactor }
        var result: [[MetricSample]] = []
        var current: [MetricSample] = []
        for sample in samples {
            guard sample.value.isFinite else {
                if !current.isEmpty { result.append(current); current = [] }
                continue
            }
            if let last = current.last, let limit, sample.date.timeIntervalSince(last.date) > limit {
                result.append(current)
                current = []
            }
            current.append(sample)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The vertical domain: `absolute` when given, otherwise the span of the finite samples
    /// padded by 8% on each side. A flat series gets a band around its value so it draws
    /// mid-height; no samples give 0…1.
    public static func domain(_ series: [[MetricSample]], absolute: ClosedRange<Double>? = nil,
                              padding: Double = 0.08) -> ClosedRange<Double> {
        if let absolute, absolute.upperBound > absolute.lowerBound { return absolute }
        let values = series.joined().map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        if hi - lo < 1e-9 {
            let band = max(abs(lo) * 0.1, 1)
            return (lo - band)...(hi + band)
        }
        let pad = (hi - lo) * padding
        return (lo - pad)...(hi + pad)
    }

    /// x of a date in a window of `window` seconds ending at `now`, across `width`.
    public static func x(_ date: Date, now: Date, window: TimeInterval, width: CGFloat) -> CGFloat {
        guard window > 0 else { return width }
        let t = 1 - now.timeIntervalSince(date) / window
        return CGFloat(t) * width
    }

    /// y of a value in `domain` across `height` (top is the domain's upper bound), clamped.
    public static func y(_ value: Double, domain: ClosedRange<Double>, height: CGFloat) -> CGFloat {
        let span = domain.upperBound - domain.lowerBound
        guard span > 0, value.isFinite else { return height }
        let f = min(max((value - domain.lowerBound) / span, 0), 1)
        return CGFloat(1 - f) * height
    }

    /// Points of one segment in a `size` box.
    public static func points(_ segment: [MetricSample], now: Date, window: TimeInterval, domain: ClosedRange<Double>,
                              size: CGSize) -> [CGPoint] {
        segment.map { CGPoint(x: x($0.date, now: now, window: window, width: size.width),
                              y: y($0.value, domain: domain, height: size.height)) }
    }

    /// Fritsch–Carlson monotone tangents: no overshoot between points, so the curve never
    /// draws a value the data does not have. Returns one tangent (dy/dx) per point.
    public static func monotoneTangents(_ p: [CGPoint]) -> [CGFloat] {
        let n = p.count
        guard n > 1 else { return Array(repeating: 0, count: n) }
        var secants = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = p[i + 1].x - p[i].x
            secants[i] = dx == 0 ? 0 : (p[i + 1].y - p[i].y) / dx
        }
        var m = [CGFloat](repeating: 0, count: n)
        m[0] = secants[0]
        m[n - 1] = secants[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                m[i] = secants[i - 1] * secants[i] <= 0 ? 0 : (secants[i - 1] + secants[i]) / 2
            }
        }
        for i in 0..<(n - 1) {
            if secants[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / secants[i], b = m[i + 1] / secants[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                m[i] = t * a * secants[i]
                m[i + 1] = t * b * secants[i]
            }
        }
        return m
    }

    /// A monotone cubic path through the points.
    public static func monotonePath(_ p: [CGPoint]) -> Path {
        var path = Path()
        guard let first = p.first else { return path }
        path.move(to: first)
        guard p.count > 1 else { return path }
        let m = monotoneTangents(p)
        for i in 0..<(p.count - 1) {
            let dx = (p[i + 1].x - p[i].x) / 3
            path.addCurve(to: p[i + 1],
                          control1: CGPoint(x: p[i].x + dx, y: p[i].y + m[i] * dx),
                          control2: CGPoint(x: p[i + 1].x - dx, y: p[i + 1].y - m[i + 1] * dx))
        }
        return path
    }

    /// The sample nearest to `date`, or nil.
    public static func nearest(_ samples: [MetricSample], to date: Date) -> MetricSample? {
        samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// A small trend line drawn in a `Canvas` (spec 4.4). Samples sit on a fixed time window
/// (`now − window … now`) so the line scrolls left and never rescales horizontally. Monotone
/// interpolation, an area fill under series 1, a dot at the live end, gaps break the line, an
/// optional dashed indigo second series, a dashed threshold line in its state colour and an
/// optional cursor. Lines are min-max decimated to two points per pixel column.
///
/// One accessibility element: its label and a "last 10 minutes: minimum, maximum" value.
public struct Sparkline: View {
    public var samples: [MetricSample]
    public var second: [MetricSample]?
    public var window: TimeInterval
    public var color: Color
    /// A fixed vertical scale (the descriptor's range) instead of the series' own span.
    public var absoluteRange: ClosedRange<Double>?
    public var threshold: Double?
    public var thresholdState: MetricState
    /// The shared time cursor (scrubbing); nil while live.
    public var cursor: Date?
    /// The right edge of the window; nil is "now".
    public var now: Date?
    public var showsArea: Bool
    public var showsEndDot: Bool
    public var lineWidth: CGFloat
    public var label: String
    public var fractionDigits: Int

    @Environment(\.colorSchemeContrast) private var contrast

    public init(samples: [MetricSample], second: [MetricSample]? = nil, window: TimeInterval = 600,
                color: Color = .accentColor, absoluteRange: ClosedRange<Double>? = nil,
                threshold: Double? = nil, thresholdState: MetricState = .caution, cursor: Date? = nil,
                now: Date? = nil, showsArea: Bool = true, showsEndDot: Bool = true, lineWidth: CGFloat = 1.5,
                label: String = "Trend", fractionDigits: Int = 1) {
        self.samples = samples
        self.second = second
        self.window = window
        self.color = color
        self.absoluteRange = absoluteRange
        self.threshold = threshold
        self.thresholdState = thresholdState
        self.cursor = cursor
        self.now = now
        self.showsArea = showsArea
        self.showsEndDot = showsEndDot
        self.lineWidth = lineWidth
        self.label = label
        self.fractionDigits = fractionDigits
    }

    public var body: some View {
        let now = self.now ?? Date()
        Canvas { context, size in
            draw(in: &context, size: size, now: now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(TrendChart.summary(samples, fractionDigits: fractionDigits))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: Date) {
        guard size.width > 2, size.height > 2 else { return }
        let inset: CGFloat = showsEndDot ? 2 : lineWidth / 2
        let plot = CGRect(x: 0, y: inset, width: size.width - inset, height: size.height - 2 * inset)
        let columns = max(Int(plot.width), 1)
        let from = now.addingTimeInterval(-window)
        let primary = SparklineGeometry.segments(samples).map {
            Decimator.minMax($0, columns: columns, from: from, to: now)
        }.filter { !$0.isEmpty }
        let secondary = (second.map { SparklineGeometry.segments($0) } ?? []).map {
            Decimator.minMax($0, columns: columns, from: from, to: now)
        }.filter { !$0.isEmpty }
        let domain = SparklineGeometry.domain(primary + secondary, absolute: absoluteRange)
        func pts(_ seg: [MetricSample]) -> [CGPoint] {
            SparklineGeometry.points(seg, now: now, window: window, domain: domain, size: plot.size)
                .map { CGPoint(x: $0.x + plot.minX, y: $0.y + plot.minY) }
        }

        if let threshold, threshold.isFinite {
            let y = SparklineGeometry.y(threshold, domain: domain, height: plot.height) + plot.minY
            if y >= plot.minY, y <= plot.maxY {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(thresholdState.color), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }

        for seg in secondary {
            let p = pts(seg)
            if p.count == 1 {
                context.fill(Path(ellipseIn: CGRect(x: p[0].x - 1, y: p[0].y - 1, width: 2, height: 2)), with: .color(.indigo))
                continue
            }
            context.stroke(SparklineGeometry.monotonePath(p), with: .color(.indigo),
                           style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [4, 3]))
        }

        for seg in primary {
            let p = pts(seg)
            guard p.count > 1 else {
                if let only = p.first {
                    context.fill(Path(ellipseIn: CGRect(x: only.x - 1, y: only.y - 1, width: 2, height: 2)), with: .color(color))
                }
                continue
            }
            let line = SparklineGeometry.monotonePath(p)
            if showsArea, contrast != .increased, let first = p.first, let last = p.last {
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: plot.maxY + inset))
                area.addLine(to: CGPoint(x: first.x, y: plot.maxY + inset))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.22), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
            }
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }

        if showsEndDot, let seg = primary.last, let last = seg.last {
            let p = pts([last])[0]
            if p.x >= plot.minX - 1 {
                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(color))
            }
        }

        if let cursor {
            let x = SparklineGeometry.x(cursor, now: now, window: window, width: plot.width) + plot.minX
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(.secondary), lineWidth: 1)
            if let nearest = SparklineGeometry.nearest(samples, to: cursor), nearest.value.isFinite {
                let p = pts([nearest])[0]
                context.stroke(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(color), lineWidth: 1)
            }
        }
    }
}
