import QalmCore
import Testing
@testable import QalmAutopilot

/// "Reset All Settings" keeps this name (QalmCore lists it by name). It must stay the real key.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        #expect(SettingsReset.moduleKept.contains(AutopilotSettings.dailySpend.name))
    }
}
