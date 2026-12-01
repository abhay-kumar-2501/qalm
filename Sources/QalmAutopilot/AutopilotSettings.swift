import Foundation
import QalmCore

/// Autopilot's setting keys (10A.4 budgets, 10A.5 app access and files, 10A.2 plan card).
///
/// The Settings pane is G's (QalmAutopilotUI). The engine and the UI meet only through Core, so
/// the pane addresses these by their string names until the keys move to Core (a Core change
/// request in the PR). Names and value shapes are therefore part of the contract.
public enum AutopilotSettings {
    /// Tool rounds per task before it pauses and asks (10A.4: 25).
    public static let maxRounds = SettingKey<Int>("autopilot.budget.maxRounds", default: 25)
    /// Active seconds per task; waiting for the user does not count (10A.4: 5 minutes).
    public static let maxActiveSeconds = SettingKey<Double>("autopilot.budget.activeSeconds", default: 300)
    /// Cost ceiling per task in US dollars (10A.4: $0.50).
    public static let maxTaskUSD = SettingKey<Double>("autopilot.budget.taskUSD", default: 0.50)
    /// Cost ceiling per day across tasks in US dollars (10A.4: $5).
    public static let maxDailyUSD = SettingKey<Double>("autopilot.budget.dailyUSD", default: 5.00)
    /// What each extension adds when the user answers "Continue" to a budget pause.
    public static let extraRounds = 10

    /// Model prices used for the cost readout and the cost budgets.
    public static let prices = SettingKey<PriceTable>("autopilot.prices", default: .defaults)

    /// Allowed roots for files (10A.5: Desktop, Documents and Downloads by default), as
    /// absolute paths; `~` is expanded.
    public static let allowedRoots = SettingKey<[String]>("autopilot.allowedRoots",
                                                          default: ["~/Desktop", "~/Documents", "~/Downloads"])

    /// The user's per-app choices by bundle ID. Written only by the Settings pane and by the
    /// first-use question for unlisted apps; the agent cannot write it. A default `deny` is
    /// lifted only by an entry here whose key is listed in `deniedAppOverrides` as well, which
    /// only the Settings pane writes after its warning.
    public static let appAccess = SettingKey<[String: AppAccessLevel]>("autopilot.appAccess", default: [:])
    /// Bundle IDs whose default `deny` the user lifted in Settings after the warning.
    public static let deniedAppOverrides = SettingKey<[String]>("autopilot.deniedAppOverrides", default: [])

    /// "Never send screenshots": switches tier 3 off (10A.5).
    public static let neverSendScreenshots = SettingKey<Bool>("autopilot.neverSendScreenshots", default: false)
    /// "Skip the plan card for tasks that only use direct APIs and need no confirmation" (10A.2).
    public static let skipPlanCard = SettingKey<Bool>("autopilot.skipPlanCard", default: false)

    /// Today's spend across tasks, for the daily ceiling.
    public static let dailySpend = SettingKey<DailySpend>("autopilot.spend.daily", default: DailySpend(day: "", usd: 0))

    /// Expands `~` and standardises each root.
    static func resolvedRoots(_ paths: [String]) -> [URL] {
        paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
    }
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
