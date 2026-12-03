import QalmCore
import SwiftUI

/// The frame every card sits in: a native card fill, an accent ring while selected, tap to select,
/// one VoiceOver element.
struct CardChrome<Content: View>: View {
    var selected: Bool
    var spoken: String
    var onSelect: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeCard()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: "Show details", onSelect)
    }
}

/// Pure rules of the tile (spec 5.1).
enum TileLayout {
    enum Kind: Equatable { case ranged, plain, vector, flag, text, empty }

    static func kind(_ value: MetricValue?, descriptor: MetricDescriptor) -> Kind {
        switch value {
        case .number?: return scaleRange(descriptor) != nil ? .ranged : .plain
        case .vector?: return .vector
        case .flag?: return .flag
        case .text?: return .text
        case nil: return .empty
        }
    }

    /// The scale a number tile draws: the descriptor's range, or 0…100 for a percentage.
    static func scaleRange(_ d: MetricDescriptor) -> ClosedRange<Double>? {
        d.range ?? (d.unit == .percent ? 0...100 : nil)
    }

    /// The fixed tile height for a kind (spec 2.3), so rows align.
    static func height(_ kind: Kind, hasTrend: Bool) -> CGFloat {
        switch kind {
        case .ranged: hasTrend ? TileHeight.trend : TileHeight.scale
        case .plain: hasTrend ? TileHeight.trend : TileHeight.value
        case .vector: TileHeight.trend
        case .flag, .empty, .text: TileHeight.value
        }
    }

    /// Fresh while younger than three sample periods (BRAND 10.8). Nil when freshness cannot be
    /// judged (no history to learn the period from).
    static func isFresh(age: TimeInterval?, period: TimeInterval?) -> Bool? {
        guard let age, let period, period > 0 else { return nil }
        return age <= 3 * period
    }

    /// "min – max" of a series in the descriptor's format.
    static func minMax(_ samples: [MetricSample], _ d: MetricDescriptor) -> String? {
        guard samples.count > 1, let stats = SeriesStats(samples) else { return nil }
        let signed = MetricPresentation.isSigned(d)
        return TelemetryFormat.value(stats.min, unit: .none, fractionDigits: d.fractionDigits, signed: signed) + " – "
            + TelemetryFormat.value(stats.max, unit: d.unit, fractionDigits: d.fractionDigits, signed: signed)
    }
}

/// One metric on a page (tile v2, spec 5.1): a ranged number gets a `ScaleBar` and, with
/// history, a `Sparkline`; a plain number a sparkline and its min – max; a vector its mean and
/// one bar per element; a flag a symbol and On/Off; text two lines. A freshness dot sits top
/// right once the metric's period is known.
struct MetricCard: View {
    var model: MetricModel
    var selected: Bool
    var onSelect: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let d = model.descriptor
        // Identifying values (addresses, names) stay masked until their card is selected.
        let masked = d.isIdentifying && !selected
        let kind = TileLayout.kind(model.reading?.value, descriptor: d)
        let height = TileLayout.height(kind, hasTrend: model.hasTrend) - 2 * NativeMetrics.padding
        CardChrome(selected: selected, spoken: spoken(masked: masked), onSelect: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                switch model.reading?.value {
                case .number(let v)? where d.unit == .seconds && v >= 120:
                    ValueReadout(label: d.title, value: PowerFlowDiagram.duration(v), state: model.state)
                case .number(let v)?:
                    ValueReadout(v, descriptor: d, signed: MetricPresentation.isSigned(d), state: model.state)
                    if let range = TileLayout.scaleRange(d) {
                        ScaleBar(value: v, descriptor: d, samples: model.samples, range: range)
                    }
                    if model.hasTrend {
                        Sparkline(samples: model.samples, window: MetricModel.window, color: metricColor(model.state),
                                  label: "\(d.title) trend", fractionDigits: d.fractionDigits)
                            .frame(maxHeight: .infinity)
                        if TileLayout.scaleRange(d) == nil, let text = TileLayout.minMax(model.samples, d) {
                            caption(text)
                        }
                    }
                case .vector(let values)?:
                    ValueReadout(label: d.title, value: masked ? "••••" : KitText.split(model.text).value,
                                 unit: masked ? "" : d.unit.symbol, spokenUnit: HUDAccessibilityText.spokenUnit(d.unit),
                                 state: model.state)
                    VectorBars(values: values, range: d.range, color: metricColor(model.state))
                        .frame(maxHeight: .infinity)
                    if let lo = values.filter(\.isFinite).min(), let hi = values.filter(\.isFinite).max() {
                        caption(TelemetryFormat.value(lo, unit: .none, fractionDigits: d.fractionDigits) + " – "
                                + TelemetryFormat.value(hi, unit: d.unit, fractionDigits: d.fractionDigits))
                    }
                case .flag(let on)?:
                    labelText(d.title)
                    HStack(spacing: 4) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        Text(on ? "On" : "Off").font(.body)
                    }
                case .text(let s)?:
                    labelText(d.title)
                    Text(masked ? "••••••••" : s)
                        .font(.callout).foregroundStyle(.primary)
                        .lineLimit(2).textSelection(.disabled)
                case nil:
                    labelText(d.title)
                    Text("--").font(.body).foregroundStyle(.tertiary)
                }
                if model.reading?.quality == .estimated {
                    TagLabel("Estimated", tint: .muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            .overlay(alignment: .topTrailing) { freshness }
        }
        .contrastStroke(contrast)
    }

    /// A 5 pt dot: filled while fresh, hollow with the age beside it once stale.
    @ViewBuilder private var freshness: some View {
        if model.descriptor.keepsHistory, let reading = model.reading,
           let fresh = TileLayout.isFresh(age: Date().timeIntervalSince(reading.date),
                                          period: SparklineGeometry.period(model.samples)) {
            HStack(spacing: 3) {
                if !fresh {
                    Text(MetricPresentation.ageLabel(Date().timeIntervalSince(reading.date)))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Circle()
                    .strokeBorder(Color.secondary, lineWidth: 1)
                    .background(Circle().fill(fresh ? Color.secondary : Color.clear))
                    .frame(width: 5, height: 5)
            }
            .accessibilityHidden(true)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
    }

    private func labelText(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
    }

    private func spoken(masked: Bool) -> String {
        guard let reading = model.reading else { return "\(model.descriptor.title), no reading" }
        if masked { return "\(model.descriptor.title), hidden. Select to reveal." }
        let value: String
        let unit: String
        if case .number(let v) = reading.value {
            value = TelemetryFormat.value(v, unit: .none, fractionDigits: model.descriptor.fractionDigits,
                                    signed: MetricPresentation.isSigned(model.descriptor))
            unit = HUDAccessibilityText.spokenUnit(model.descriptor.unit)
        } else {
            value = MetricPresentation.copyText(reading, descriptor: model.descriptor)
            unit = ""
        }
        var text = HUDAccessibilityText.phrase(label: model.descriptor.title, value: value, unit: unit, state: model.state)
        if model.hasTrend { text += ". " + TrendChart.summary(model.samples, fractionDigits: model.descriptor.fractionDigits) }
        return text
    }
}

/// A section heading in `.headline`.
struct SectionHeading: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}
