import QalmCore
import SwiftUI

/// A threshold mark on a scale: where it sits and which state it starts.
public struct ScaleThreshold: Sendable, Equatable {
    public var value: Double
    public var state: MetricState
    public init(_ value: Double, _ state: MetricState) {
        self.value = value
        self.state = state
    }
}

/// Pure geometry for `ScaleBar` and the other linear scales (spec 4.3).
public enum ScaleGeometry {
    /// 0…1 position of `value` in `range`, clamped; nil for a non-finite value or an empty range.
    public static func fraction(_ value: Double, in range: ClosedRange<Double>) -> Double? {
        MetricPresentation.fraction(value, range: range)
    }

    /// Major graduations at 0, 25, 50, 75 and 100% of the range, as fractions.
    public static let majorTicks: [Double] = [0, 0.25, 0.5, 0.75, 1]
    /// Minor graduations at the 12.5% steps between the majors.
    public static let minorTicks: [Double] = [0.125, 0.375, 0.625, 0.875]

    /// Graduations every `step` units across `range` (for "every 100 nits"), as fractions.
    public static func ticks(every step: Double, in range: ClosedRange<Double>) -> [Double] {
        let span = range.upperBound - range.lowerBound
        guard step > 0, span > 0 else { return [] }
        var result: [Double] = []
        var v = (range.lowerBound / step).rounded(.up) * step
        while v <= range.upperBound + 1e-9, result.count < 200 {
            result.append((v - range.lowerBound) / span)
            v += step
        }
        return result
    }

    /// The threshold marks a descriptor defines, in value order.
    public static func thresholds(_ d: MetricDescriptor) -> [ScaleThreshold] {
        var marks: [ScaleThreshold] = []
        if let v = d.criticalBelow { marks.append(.init(v, .warning)) }
        if let v = d.warnBelow { marks.append(.init(v, .caution)) }
        if let v = d.warnAbove { marks.append(.init(v, .caution)) }
        if let v = d.criticalAbove { marks.append(.init(v, .warning)) }
        return marks.sorted { $0.value < $1.value }
    }

    /// The filled span as fractions `(start, end)`, start <= end. A signed range
    /// (`lowerBound < 0 < upperBound`) fills from the zero mark; otherwise from the left edge.
    /// A `band` fills from its lower to its upper value instead (a range bar such as "today 14–82%").
    public static func fill(value: Double?, range: ClosedRange<Double>, band: ClosedRange<Double>? = nil) -> (start: Double, end: Double) {
        if let band {
            let a = fraction(band.lowerBound, in: range) ?? 0, b = fraction(band.upperBound, in: range) ?? 0
            return (min(a, b), max(a, b))
        }
        guard let value, let f = fraction(value, in: range) else { return (0, 0) }
        if range.lowerBound < 0, range.upperBound > 0, let zero = fraction(0, in: range) {
            return (min(zero, f), max(zero, f))
        }
        return (0, f)
    }

    /// Minimum and maximum of the finite samples, for the witness marks.
    public static func witness(_ samples: [MetricSample]) -> ClosedRange<Double>? {
        let values = samples.map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return nil }
        return lo...hi
    }

    /// The state of a value against a list of thresholds (highest applicable wins), for scales
    /// whose marks do not come from a descriptor.
    public static func state(_ value: Double, thresholds: [ScaleThreshold], below: Bool = false) -> MetricState {
        var state = MetricState.normal
        for t in thresholds where below ? value <= t.value : value >= t.value { state = max(state, t.state) }
        return state
    }
}

/// An extra pointer drawn on a `ScaleBar` (a second reading on the same track, such as the
/// brightness slider under the nits scale).
public struct ScaleMarker: Sendable, Equatable {
    public enum Edge: Sendable { case above, below }
    public var fraction: Double
    public var edge: Edge
    public init(fraction: Double, edge: Edge = .below) {
        self.fraction = fraction
        self.edge = edge
    }
}

/// A linear engineering scale (spec 4.3): a 6 pt capsule track, the fill to the value in the
/// metric's colour, a pointer above the fill end, graduations below (major at quarters, minor at
/// eighths), threshold ticks across the track in their state colours, witness marks for the
/// minimum and maximum seen, and optional end labels. 22 pt tall without labels, 34 with.
///
/// `ScaleBar(value: 82, descriptor: percentDescriptor, samples: model.samples)`, or
/// `ScaleBar(value: -61, range: -90 ... -30, thresholds: [.init(-70, .caution)], ...)`.
public struct ScaleBar: View {
    public var value: Double?
    public var range: ClosedRange<Double>
    public var thresholds: [ScaleThreshold]
    public var witness: ClosedRange<Double>?
    public var state: MetricState
    public var band: ClosedRange<Double>?
    public var markers: [ScaleMarker]
    /// Graduations every this many units instead of the quarter/eighth scheme.
    public var tickStep: Double?
    public var showsLabels: Bool
    public var unit: MetricUnit
    public var fractionDigits: Int
    public var label: String
    /// A block from the left edge up to this value in the track colour (the Wi-Fi noise floor).
    public var floorValue: Double?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.instrumentMotion) private var motion

    public static let barHeight: CGFloat = 22
    public static let labelledHeight: CGFloat = 34

    public init(value: Double?, range: ClosedRange<Double>, thresholds: [ScaleThreshold] = [],
                witness: ClosedRange<Double>? = nil, state: MetricState = .normal, band: ClosedRange<Double>? = nil,
                markers: [ScaleMarker] = [], tickStep: Double? = nil, showsLabels: Bool = false,
                unit: MetricUnit = .none, fractionDigits: Int = 0, label: String = "Scale", floorValue: Double? = nil) {
        self.value = value
        self.range = range.upperBound > range.lowerBound ? range : range.lowerBound...(range.lowerBound + 1)
        self.thresholds = thresholds
        self.witness = witness
        self.state = state
        self.band = band
        self.markers = markers
        self.tickStep = tickStep
        self.showsLabels = showsLabels
        self.unit = unit
        self.fractionDigits = fractionDigits
        self.label = label
        self.floorValue = floorValue
    }

    /// From a descriptor: its range (or `range`), thresholds, state and unit; witness marks from
    /// the samples.
    public init(value: Double?, descriptor: MetricDescriptor, samples: [MetricSample] = [],
                range: ClosedRange<Double>? = nil, showsLabels: Bool = false, label: String? = nil) {
        let r = range ?? descriptor.range ?? (descriptor.unit == .percent ? 0...100 : 0...max(value ?? 1, 1))
        self.init(value: value, range: r, thresholds: ScaleGeometry.thresholds(descriptor),
                  witness: ScaleGeometry.witness(samples), state: value.map { descriptor.state(for: $0) } ?? .normal,
                  showsLabels: showsLabels, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                  label: label ?? descriptor.title)
    }

    public var body: some View {
        let fill = ScaleGeometry.fill(value: value, range: range, band: band)
        Canvas { context, size in
            draw(&context, size: size, fill: fill)
        }
        .frame(height: showsLabels ? Self.labelledHeight : Self.barHeight)
        .animation(Instrument.resolved(Instrument.settle, reduceMotion: reduceMotion, motion: motion), value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
    }

    var spokenValue: String {
        guard let value, value.isFinite else { return "no reading" }
        let unitWord = HUDAccessibilityText.spokenUnit(unit)
        func f(_ v: Double) -> String { TelemetryFormat.value(v, unit: .none, fractionDigits: fractionDigits) }
        var parts = [unitWord.isEmpty ? f(value) : "\(f(value)) \(unitWord)"]
        if state != .normal { parts.append(state.rawValue) }
        parts.append("scale \(f(range.lowerBound)) to \(f(range.upperBound))")
        if let witness { parts.append("seen \(f(witness.lowerBound)) to \(f(witness.upperBound))") }
        return parts.joined(separator: ", ")
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, fill: (start: Double, end: Double)) {
        let inset: CGFloat = 4
        let w = max(size.width - 2 * inset, 1)
        func x(_ f: Double) -> CGFloat { inset + CGFloat(min(max(f, 0), 1)) * w }
        let trackY: CGFloat = 7, trackH: CGFloat = 6
        let track = CGRect(x: inset, y: trackY, width: w, height: trackH)
        let graduation = InstrumentInk.graduation(contrast)

        context.fill(Path(roundedRect: track, cornerRadius: trackH / 2), with: .color(InstrumentInk.track))
        if let floorValue, let f = ScaleGeometry.fraction(floorValue, in: range), f > 0 {
            let rect = CGRect(x: inset, y: trackY, width: x(f) - inset, height: trackH)
            context.fill(Path(roundedRect: rect, cornerRadius: trackH / 2), with: .color(Color.secondary.opacity(0.35)))
        }
        if fill.end > fill.start {
            let rect = CGRect(x: x(fill.start), y: trackY, width: max(x(fill.end) - x(fill.start), trackH), height: trackH)
            context.fill(Path(roundedRect: rect, cornerRadius: trackH / 2), with: .color(metricColor(state)))
        }
        // Graduations below the track.
        let ticks: [(Double, Bool)] = tickStep.map { step in
            ScaleGeometry.ticks(every: step, in: range).map { ($0, true) }
        } ?? (ScaleGeometry.majorTicks.map { ($0, true) } + ScaleGeometry.minorTicks.map { ($0, false) })
        for (f, major) in ticks {
            var p = Path()
            p.move(to: CGPoint(x: x(f), y: trackY + trackH + 1))
            p.addLine(to: CGPoint(x: x(f), y: trackY + trackH + 1 + (major ? 6 : 3)))
            context.stroke(p, with: .color(graduation), lineWidth: 1)
        }
        // Threshold ticks across the track.
        for t in thresholds {
            guard let f = ScaleGeometry.fraction(t.value, in: range) else { continue }
            let rect = CGRect(x: x(f) - 1, y: trackY - 2, width: 2, height: trackH + 4)
            context.fill(Path(rect), with: .color(t.state.color))
        }
        // Witness marks above the track.
        if let witness {
            for v in [witness.lowerBound, witness.upperBound] {
                guard let f = ScaleGeometry.fraction(v, in: range) else { continue }
                context.fill(Path(CGRect(x: x(f) - 0.5, y: 0, width: 1, height: 6)), with: .color(.secondary))
            }
        }
        // Pointer above the fill end (or the band's ends).
        if band == nil, let value, let f = ScaleGeometry.fraction(value, in: range) {
            drawPointer(&context, at: x(f), y: trackY - 1, up: false, color: metricColor(state))
        }
        for marker in markers {
            let px = x(marker.fraction)
            switch marker.edge {
            case .above: drawPointer(&context, at: px, y: trackY - 1, up: false, color: .secondary)
            case .below: drawPointer(&context, at: px, y: trackY + trackH + 1, up: true, color: .secondary)
            }
        }
        if showsLabels {
            let lo = context.resolve(Text(TelemetryFormat.value(range.lowerBound, unit: unit, fractionDigits: 0))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary))
            let hi = context.resolve(Text(TelemetryFormat.value(range.upperBound, unit: unit, fractionDigits: 0))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary))
            context.draw(lo, at: CGPoint(x: inset, y: size.height), anchor: .bottomLeading)
            context.draw(hi, at: CGPoint(x: size.width - inset, y: size.height), anchor: .bottomTrailing)
        }
    }

    private func drawPointer(_ context: inout GraphicsContext, at x: CGFloat, y: CGFloat, up: Bool, color: Color) {
        var p = Path()
        if up {
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - 3, y: y + 5))
            p.addLine(to: CGPoint(x: x + 3, y: y + 5))
        } else {
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - 3, y: y - 5))
            p.addLine(to: CGPoint(x: x + 3, y: y - 5))
        }
        p.closeSubpath()
        context.fill(p, with: .color(color))
    }
}

/// A 6-step level (the power-flow rail rows): six small cells, the first `n` filled.
struct StepLevel: View {
    var fraction: Double
    var steps: Int = 6
    var color: Color = .accentColor

    /// Filled cells for a 0…1 fraction: any positive value lights at least one.
    static func filled(_ fraction: Double, steps: Int) -> Int {
        guard fraction.isFinite, fraction > 0, steps > 0 else { return 0 }
        return min(max(Int((fraction * Double(steps)).rounded(.up)), 1), steps)
    }

    var body: some View {
        let n = Self.filled(fraction, steps: steps)
        Canvas { context, size in
            let gap: CGFloat = 2
            let cell = (size.width - gap * CGFloat(steps - 1)) / CGFloat(steps)
            for i in 0..<steps {
                let rect = CGRect(x: CGFloat(i) * (cell + gap), y: 0, width: cell, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(i < n ? color : InstrumentInk.track))
            }
        }
        .accessibilityHidden(true)
    }
}
