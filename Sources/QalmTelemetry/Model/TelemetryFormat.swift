import Foundation
import QalmCore

/// Telemetry's value text: `HUDFormat`, except that durations read as words ("26 min", "1 h 5 min")
/// instead of a raw number of seconds.
enum TelemetryFormat {
    static func value(_ value: Double, unit: MetricUnit, fractionDigits: Int = 0,
                      signed: Bool = false, width: Int? = nil) -> String {
        if unit == .seconds, value.isFinite { return duration(value) }
        return HUDFormat.value(value, unit: unit, fractionDigits: fractionDigits, signed: signed, width: width)
    }

    /// "45 s", "26 min", "1 h 5 min", "2 d 3 h". Negative values read as zero.
    static func duration(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded())
        if total < 60 { return "\(total) s" }
        let minutes = (total + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days) d" : "\(days) d \(hours % 24) h"
    }
}
