import Foundation
import QalmCore

/// How a page is presented (spec 1, 3.1): its instruments and tiles, or one sortable table of the
/// same metrics (spec 4.15). Table mode is a presentation of a page, not a page.
public enum TelemetryViewMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case instruments
    case table

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .instruments: "Instruments"
        case .table: "Table"
        }
    }

    public var systemImage: String {
        switch self {
        case .instruments: "gauge.with.dots.needle.50percent"
        case .table: "tablecells"
        }
    }

    /// The other mode (⌘T).
    public var toggled: TelemetryViewMode { self == .table ? .instruments : .table }
}

public extension SettingKey where Value == TelemetryViewMode {
    /// `telemetry.viewMode`: Instruments (default) or Table, kept across launches.
    static var telemetryViewMode: SettingKey<TelemetryViewMode> {
        SettingKey<TelemetryViewMode>("telemetry.viewMode", default: .instruments)
    }
}
