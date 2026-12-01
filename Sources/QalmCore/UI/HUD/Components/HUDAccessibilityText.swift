import Foundation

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

