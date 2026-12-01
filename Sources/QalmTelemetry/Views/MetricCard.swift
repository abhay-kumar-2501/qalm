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

/// One metric on a page: label, value, unit, state, and a trend when it keeps history.
struct MetricCard: View {
    var model: MetricModel
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let d = model.descriptor
        // Identifying values (addresses, names) stay masked until their card is selected.
        let masked = d.isIdentifying && !selected
        CardChrome(selected: selected, spoken: spoken(masked: masked), onSelect: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                switch model.reading?.value {
                case .number(let v)?:
                    ValueReadout(v, descriptor: d, signed: MetricPresentation.isSigned(d), state: model.state)
                    if d.unit == .percent, let f = MetricPresentation.fraction(v, range: d.range ?? 0...100) {
                        LevelGauge(level: f, color: metricColor(model.state), label: d.title)
                    }
                    trend
                case .vector(let values)?:
                    ValueReadout(label: d.title, value: masked ? "••••" : model.text, state: model.state)
                    VectorBars(values: values, range: d.range, color: metricColor(model.state))
                case .flag(let on)?:
                    labelText(d.title)
                    TagLabel(on ? "On" : "Off", tint: on ? .accent : .primary)
                case .text(let s)?:
                    labelText(d.title)
                    Text(masked ? "••••••••" : s)
                        .font(.body).foregroundStyle(.primary)
                        .lineLimit(2).textSelection(.disabled)
                case nil:
                    labelText(d.title)
                    Text("--").font(.body).foregroundStyle(.tertiary)
                }
                if model.reading?.quality == .estimated {
                    TagLabel("Estimated", tint: .muted)
                }
            }
        }
    }

    @ViewBuilder private var trend: some View {
        if model.hasTrend {
            TrendChart(samples: model.samples, color: metricColor(model.state),
                       unit: model.descriptor.unit, fractionDigits: model.descriptor.fractionDigits,
                       label: "\(model.descriptor.title) trend", showsAxis: false)
                .frame(height: 44)
        }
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
            value = HUDFormat.value(v, unit: .none, fractionDigits: model.descriptor.fractionDigits,
                                    signed: MetricPresentation.isSigned(model.descriptor))
            unit = HUDAccessibilityText.spokenUnit(model.descriptor.unit)
        } else {
            value = MetricPresentation.copyText(reading, descriptor: model.descriptor)
            unit = ""
        }
        return HUDAccessibilityText.phrase(label: model.descriptor.title, value: value, unit: unit, state: model.state)
    }
}

/// A ring gauge card: used on the Overview for CPU, GPU, memory pressure and SoC temperature.
struct GaugeCard: View {
    var model: MetricModel
    var label: String
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let d = model.descriptor
        let number = model.reading?.value.number
        let fraction = number.flatMap { MetricPresentation.fraction($0, range: d.range ?? (d.unit == .percent ? 0...100 : nil)) } ?? 0
        CardChrome(selected: selected, spoken: HUDAccessibilityText.phrase(
            label: label, value: number.map { HUDFormat.value($0, unit: .none, fractionDigits: d.fractionDigits) } ?? "no reading",
            unit: HUDAccessibilityText.spokenUnit(d.unit), state: model.state), onSelect: onSelect) {
            VStack(spacing: 8) {
                RingGauge(fraction: fraction, color: metricColor(model.state))
                    .frame(width: 72, height: 72)
                    .overlay {
                        Text(model.text).font(.body.weight(.medium)).monospacedDigit().foregroundStyle(.primary)
                            .minimumScaleFactor(0.6).lineLimit(1).padding(10)
                    }
                Text(label).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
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
