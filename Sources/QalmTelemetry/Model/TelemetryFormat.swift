import Foundation
import QalmCore

/// Telemetry's value text: `HUDFormat`, except that durations read as words ("26 min", "1 h 5 min")
/// instead of a raw number of seconds. Use `HUDFormat` where the number and unit must stay apart
/// (the export's unit column, copied text) or for rates (slopes, deltas).
enum TelemetryFormat {
    static func isDuration(_ unit: MetricUnit) -> Bool { unit == .seconds }

    static func value(_ value: Double, unit: MetricUnit, fractionDigits: Int = 0,
                      signed: Bool = false, width: Int? = nil) -> String {
        guard isDuration(unit), value.isFinite else {
            return HUDFormat.value(value, unit: unit, fractionDigits: fractionDigits, signed: signed, width: width)
        }
        let text = duration(abs(value))
        if value < 0, text != "0 s" { return "-" + text }
        return signed && text != "0 s" ? "+" + text : text
    }

    /// The value without a separate unit: durations carry their unit in the words, others drop it.
    static func plain(_ value: Double, descriptor d: MetricDescriptor, fractionDigits: Int? = nil, signed: Bool = false) -> String {
        if isDuration(d.unit) { return self.value(value, unit: d.unit, signed: signed) }
        return HUDFormat.value(value, unit: .none, fractionDigits: fractionDigits ?? d.fractionDigits, signed: signed)
    }

    /// "lo – hi" in the descriptor's format; the unit follows the high end, or both ends are durations.
    static func range(_ lo: Double, _ hi: Double, descriptor d: MetricDescriptor, signed: Bool = false) -> String {
        if isDuration(d.unit) { return value(lo, unit: d.unit, signed: signed) + " – " + value(hi, unit: d.unit, signed: signed) }
        return HUDFormat.value(lo, unit: .none, fractionDigits: d.fractionDigits, signed: signed) + " – "
            + HUDFormat.value(hi, unit: d.unit, fractionDigits: d.fractionDigits, signed: signed)
    }

    /// The unit for VoiceOver; none for durations, whose words already say it.
    static func spokenUnit(_ unit: MetricUnit) -> String { isDuration(unit) ? "" : HUDAccessibilityText.spokenUnit(unit) }

    /// "45 s", "26 min", "1 h 5 min", "2 d 3 h". Negative values read as zero; huge values are capped.
    static func duration(_ seconds: Double) -> String {
        let total = Int(min(max(seconds.isFinite ? seconds : 0, 0), 1e10).rounded())
        if total < 60 { return "\(total) s" }
        let minutes = (total + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days) d" : "\(days) d \(hours % 24) h"
    }
}
