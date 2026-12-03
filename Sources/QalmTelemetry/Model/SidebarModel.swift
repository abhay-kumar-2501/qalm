import Foundation
import QalmCore

/// What one sidebar row shows beside its title (spec 3.2): the glance value, its state and the
/// last two minutes of samples. Pure, built from a metric model's descriptor, reading and samples.
public struct SidebarGlance: Equatable, Sendable {
    public static let trendWindow: TimeInterval = 120

    public var text: String
    public var state: MetricState
    public var samples: [MetricSample]

    /// Nil when the page has no glance metric or no reading yet.
    public static func make(descriptor: MetricDescriptor?, reading: MetricReading?, samples: [MetricSample], now: Date) -> SidebarGlance? {
        guard let descriptor, let number = reading?.value.number else { return nil }
        let digits = descriptor.unit == .percent || descriptor.unit == .celsius ? 0 : descriptor.fractionDigits
        let text = TelemetryFormat.value(number, unit: descriptor.unit, fractionDigits: digits)
        let cutoff = now.addingTimeInterval(-trendWindow)
        return SidebarGlance(text: text, state: descriptor.state(for: number), samples: samples.filter { $0.date >= cutoff })
    }

    /// VoiceOver value: "7.1 watts" or "95 degrees Celsius, caution".
    public func spoken(_ descriptor: MetricDescriptor) -> String {
        let value = text.components(separatedBy: HUDFormat.thinSpace).first ?? text
        let unit = HUDAccessibilityText.spokenUnit(descriptor.unit)
        var words = unit.isEmpty ? value : "\(value) \(unit)"
        if state != .normal { words += ", \(state.rawValue)" }
        return words
    }
}

/// Column widths of the window (spec 1).
public enum TelemetryColumns {
    public static let sidebarWidth: CGFloat = 184
    public static let railWidth: CGFloat = 72
    public static let inspectorWidth: CGFloat = 300

    /// Full sidebar at 980 pt and wider, the icon rail below.
    public static func showsFullSidebar(windowWidth: CGFloat) -> Bool { windowWidth >= 980 }

    /// Below 860 pt the inspector overlays the page instead of taking a column.
    public static func inspectorOverlays(windowWidth: CGFloat) -> Bool { windowWidth < 860 }
}
