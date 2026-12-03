import Foundation

/// Deprecated bridge (UI-PRD 3.10): number formatting moved to `QFormat`. Kept until P10 so
/// existing call sites compile; new code uses `QFormat`.
public enum HUDFormat {
    public static var thinSpace: String { QFormat.thinSpace }
    public static var figureSpace: String { QFormat.figureSpace }

    static func prefixable(_ unit: MetricUnit) -> Bool { QFormat.prefixable(unit) }

    public static func value(_ value: Double, unit: MetricUnit, fractionDigits: Int = 0,
                             signed: Bool = false, width: Int? = nil) -> String {
        QFormat.value(value, unit: unit, fractionDigits: fractionDigits, signed: signed, width: width)
    }

    public static func reading(_ value: MetricValue, descriptor: MetricDescriptor, signed: Bool = false) -> String {
        QFormat.reading(value, descriptor: descriptor, signed: signed)
    }

    public static func duration(_ seconds: TimeInterval) -> String { QFormat.duration(seconds) }

    /// Island only, until P4d: label text drawn lowercase. Lumen draws labels as written.
    public static func label(_ text: String) -> String { text.lowercased() }
}
