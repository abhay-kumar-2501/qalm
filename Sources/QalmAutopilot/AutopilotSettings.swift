import Foundation
import QalmCore

/// The engine's own settings. Every key the Settings pane or the tools also use lives in Core
/// (`QalmCore/Autopilot/AutopilotSettings.swift`); only engine bookkeeping stays here.
public enum AutopilotSettings {
    /// What each extension adds when the user answers "Continue" to a budget pause.
    public static let extraRounds = 10

    /// Today's spend across tasks, for the daily ceiling.
    public static let dailySpend = SettingKey<DailySpend>("autopilot.spend.daily", default: DailySpend(day: "", usd: 0))
}

/// Spend on one calendar day (local time), `day` as `yyyy-MM-dd`.
public struct DailySpend: Codable, Sendable, Equatable {
    public var day: String
    public var usd: Double

    public init(day: String, usd: Double) {
        self.day = day
        self.usd = usd
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
