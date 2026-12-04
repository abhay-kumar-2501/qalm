import QalmCore
import Testing
@testable import QalmTime

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        let names = [SettingKey<TimerBook>.timeTimers.name, SettingKey<[Double]>.timeRecentDurations.name,
                     SettingKey<FocusLedger>.timeFocusLedger.name]
        for key in names { #expect(SettingsReset.moduleKept.contains(key), "\(key)") }
    }
}
