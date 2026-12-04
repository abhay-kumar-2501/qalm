import QalmCore
import Testing
@testable import QalmScale

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        #expect(SettingsReset.moduleKept.contains(ScaleSettings.calibrations.name))
        for retired in ScaleSettings.retiredKeys { #expect(!SettingsReset.kept.contains(retired), "\(retired)") }
    }
}
