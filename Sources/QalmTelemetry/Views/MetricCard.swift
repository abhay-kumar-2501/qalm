import QalmCore
import SwiftUI

/// The frame every card sits in: raised surface, hairline border, a focus mark while selected,
/// tap to select, one VoiceOver element.
struct CardChrome<Content: View>: View {
    var selected: Bool
    var spoken: String
    var onSelect: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        content
            .padding(HUDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
            .hudFocusBorder(selected)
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
                    HUDReadout(v, descriptor: d, signed: MetricPresentation.isSigned(d), state: model.state)
                    if d.unit == .percent, let f = MetricPresentation.fraction(v, range: d.range ?? 0...100) {
                        HUDBarGauge(level: f, tint: model.state == .normal ? .accent : model.state.tint, label: d.title)
                    }
                    trend
                case .vector(let values)?:
                    HUDReadout(label: d.title, value: masked ? "••••" : model.text, unit: "", state: model.state)
                    VectorBars(values: values, range: d.range, tint: model.state == .normal ? .accent : model.state.tint)
                case .flag(let on)?:
                    labelText(d.title)
                    HUDChip(on ? "On" : "Off", tint: on ? .accent : .primary)
                case .text(let s)?:
                    labelText(d.title)
                    Text(masked ? "••••••••" : s)
                        .font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
                        .lineLimit(2).textSelection(.disabled)
                case nil:
                    labelText(d.title)
                    Text("--").font(HUDFont.value).foregroundStyle(HUDColor.textTertiary)
                }
                if model.reading?.quality == .estimated {
                    HUDChip("Estimated", tint: .caution)
                }
            }
        }
    }

    @ViewBuilder private var trend: some View {
        if model.hasTrend {
            HUDSparkline(samples: model.samples, tint: model.state == .normal ? .accent : model.state.tint,
                         unit: model.descriptor.unit, fractionDigits: model.descriptor.fractionDigits,
                         label: "\(model.descriptor.title) trend")
                .frame(height: 44)
        }
    }

    private func labelText(_ text: String) -> some View {
        Text(HUDFormat.label(text)).font(HUDFont.label).tracking(HUDFont.labelTracking)
            .foregroundStyle(HUDColor.textSecondary).lineLimit(1)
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
        let tint: HUDTint = model.state == .normal ? .accent : model.state.tint
        CardChrome(selected: selected, spoken: HUDAccessibilityText.phrase(
            label: label, value: number.map { HUDFormat.value($0, unit: .none, fractionDigits: d.fractionDigits) } ?? "no reading",
            unit: HUDAccessibilityText.spokenUnit(d.unit), state: model.state), onSelect: onSelect) {
            VStack(spacing: 8) {
                RingGauge(fraction: fraction, tint: tint, lineWidth: 6)
                    .frame(width: 72, height: 72)
                    .overlay {
                        Text(model.text).font(HUDFont.value).monospacedDigit().foregroundStyle(HUDColor.textPrimary)
                            .minimumScaleFactor(0.6).lineLimit(1).padding(8)
                    }
                Text(HUDFormat.label(label)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textSecondary)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// A section heading: label style, with the sub-branch name.
struct SectionHeading: View {
    var title: String
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(HUDFormat.label(title)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(height: HUDMetrics.hairline)
        }
        .accessibilityAddTraits(.isHeader)
    }
}
