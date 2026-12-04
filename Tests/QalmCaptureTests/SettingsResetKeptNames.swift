import QalmCore
import Testing
@testable import QalmCapture

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        #expect(SettingsReset.moduleKept.contains(RecentColors.key.name))
    }
}
