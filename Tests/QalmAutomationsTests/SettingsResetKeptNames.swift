import QalmCore
import Testing
@testable import QalmAutomations

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        #expect(SettingsReset.moduleKept.contains(AutomationEngine.pausedKey.name))
    }
}
