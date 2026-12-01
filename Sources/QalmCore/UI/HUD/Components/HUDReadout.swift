import SwiftUI

/// Pure text for VoiceOver, so the phrases can be tested.
public enum HUDAccessibilityText {
    /// A unit as spoken: `°C` is "degrees Celsius", `W` is "watts", `%` is "percent".
    public static func spokenUnit(_ unit: MetricUnit) -> String {
        switch unit {
        case .nits: "nits"
        case .lux: "lux"
        case .percent: "percent"
        case .ratio: ""
        case .hertz: "hertz"
        case .kilohertz: "kilohertz"
        case .bits: "bits"
        case .decibels: "decibels"
        case .dBm: "decibel milliwatts"
        case .celsius: "degrees Celsius"
        case .volts: "volts"
        case .milliamperes: "milliamperes"
        case .watts: "watts"
        case .milliampereHours: "milliampere hours"
        case .wattHours: "watt hours"
        case .bytes: "bytes"
        case .bytesPerSecond: "bytes per second"
        case .bitsPerSecond: "bits per second"
        case .megabitsPerSecond: "megabits per second"
        case .grams: "grams"
        case .degrees: "degrees"
        case .seconds: "seconds"
        case .count, .none: ""
        case .custom(let s): s
        }
    }

    /// "Battery temperature, 31.2 degrees Celsius, normal". Empty parts are left out.
    public static func phrase(label: String, value: String, unit: String, state: MetricState?) -> String {
        let valueAndUnit = unit.isEmpty ? value : "\(value) \(unit)"
        return [label, valueAndUnit, state?.rawValue ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Phrase from a metric unit instead of an already spoken one.
    public static func phrase(label: String, value: String, unit: MetricUnit, state: MetricState?) -> String {
        phrase(label: label, value: value, unit: spokenUnit(unit), state: state)
    }
}

/// Direction of a change next to a readout.
public enum HUDDelta: Sendable, Equatable {
    case up, down, flat

    public init(change: Double, epsilon: Double = 0) {
        self = change > epsilon ? .up : change < -epsilon ? .down : .flat
    }

    var arrow: String {
        switch self {
        case .up: "↑"
        case .down: "↓"
        case .flat: "→"
        }
    }

    var spoken: String {
        switch self {
        case .up: "rising"
        case .down: "falling"
        case .flat: "steady"
        }
    }
}

/// The basic cell (spec 5.6): label, value, unit, optional delta arrow and state.
/// Caution and warning always show their glyph (▲ ✕) as well as the colour. One accessibility element.
public struct HUDReadout: View {
    public var label: String
    public var value: String
    public var unit: String
    public var spokenUnit: String
    public var delta: HUDDelta?
    public var state: MetricState?
    @Environment(\.hudRendering) private var rendering

    /// From pre-formatted strings. `spokenUnit` defaults to `unit`.
    public init(label: String, value: String, unit: String = "", spokenUnit: String? = nil,
                delta: HUDDelta? = nil, state: MetricState? = nil) {
        self.label = label
        self.value = value
        self.unit = unit
        self.spokenUnit = spokenUnit ?? unit
        self.delta = delta
        self.state = state
    }

    /// From a number and its descriptor: formatted with `HUDFormat`, the number and unit split on
    /// the thin space. The label defaults to the descriptor's title and the state to the
    /// descriptor's thresholds.
    public init(_ number: Double, descriptor: MetricDescriptor, label: String? = nil, signed: Bool = false,
                delta: HUDDelta? = nil, state: MetricState? = nil) {
        let formatted = HUDFormat.value(number, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                                        signed: signed)
        let parts = HUDReadout.split(formatted)
        self.init(label: label ?? descriptor.title, value: parts.value, unit: parts.unit,
                  spokenUnit: HUDAccessibilityText.spokenUnit(descriptor.unit), delta: delta,
                  state: state ?? descriptor.state(for: number))
    }

    /// Splits "41.2 °C" (thin space) into ("41.2", "°C").
    public static func split(_ formatted: String) -> (value: String, unit: String) {
        guard let range = formatted.range(of: HUDFormat.thinSpace) else { return (formatted, "") }
        return (String(formatted[..<range.lowerBound]), String(formatted[range.upperBound...]))
    }

    /// The single phrase VoiceOver reads.
    public var spokenPhrase: String {
        var phrase = HUDAccessibilityText.phrase(label: label, value: value, unit: spokenUnit, state: state)
        if let delta { phrase += ", \(delta.spoken)" }
        return phrase
    }

    public var body: some View {
        let a11y = rendering.accessibility
        let stateColor = state.map { HUDColor.state($0) }
        let valueColor = (state != nil && state != .normal) ? (stateColor ?? HUDColor.textPrimary) : HUDColor.textPrimary
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .textCase(HUDFont.labelCase)
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let glyph = state?.glyph, let stateColor {
                    Text(glyph).font(HUDFont.label).foregroundStyle(stateColor)
                }
                valueText(valueColor, a11y: a11y)
                if !unit.isEmpty {
                    Text(unit)
                        .font(HUDFont.body)
                        .foregroundStyle(HUDColor.secondaryText(a11y))
                        .lineLimit(1)
                }
                if let delta {
                    Text(delta.arrow)
                        .font(HUDFont.label)
                        .foregroundStyle(HUDColor.secondaryText(a11y))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenPhrase)
    }

    @ViewBuilder
    private func valueText(_ color: Color, a11y: HUDAccessibility) -> some View {
        let text = Text(value)
            .font(HUDFont.value)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
        if HUDMotion.allowsDecorativeMotion(a11y) {
            text.contentTransition(.numericText())
                .animation(HUDMotion.resolved(.value, for: a11y), value: value)
        } else {
            text
        }
    }
}
