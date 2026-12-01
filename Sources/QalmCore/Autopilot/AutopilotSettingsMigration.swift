import Foundation

/// One-time move of the Autopilot settings written under their earlier names (v2 pre-release):
/// `autopilot.budget.activeMinutes` (minutes) became `autopilot.budget.activeSeconds`,
/// `autopilot.budget.costUSD` became `autopilot.budget.taskUSD`, and `autopilot.priceTable` changed
/// from an array of rows to a table object. Safe to run on every launch: it does nothing once the
/// old keys are gone, and never overwrites a value already stored under a new key.
public enum AutopilotSettingsMigration {
    static let oldActiveMinutes = "autopilot.budget.activeMinutes"
    static let oldCostUSD = "autopilot.budget.costUSD"

    @MainActor public static func run(on store: SettingsStore) {
        if let raw = store.rawValue(oldActiveMinutes) {
            if store.rawValue(SettingKey<Double>.autopilotActiveSeconds.name) == nil, let minutes = number(raw), minutes > 0 {
                let range = AutopilotSettingRanges.activeSeconds
                store.set(.autopilotActiveSeconds, min(max(minutes * 60, range.lowerBound), range.upperBound))
            }
            store.removeRaw(oldActiveMinutes)
        }
        if let raw = store.rawValue(oldCostUSD) {
            if store.rawValue(SettingKey<Double>.autopilotTaskUSD.name) == nil, let dollars = number(raw), dollars > 0 {
                let range = AutopilotSettingRanges.taskUSD
                store.set(.autopilotTaskUSD, min(max(dollars, range.lowerBound), range.upperBound))
            }
            store.removeRaw(oldCostUSD)
        }
        // The old table was an array of rows; the new one is an object that holds them. Its rows
        // carried no cache or long-context rates, so it is dropped and the built-in prices apply.
        let priceTable = SettingKey<AutopilotPriceTable>.autopilotPriceTable.name
        if case .array? = store.rawValue(priceTable) { store.removeRaw(priceTable) }
    }

    private static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .int(let i): Double(i)
        case .double(let d): d.isFinite ? d : nil
        default: nil
        }
    }
}
