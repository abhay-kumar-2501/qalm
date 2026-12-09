import QalmCore
import Testing
@testable import QalmScale

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        // v2 is still listed (it holds a calibration until it is migrated).
        #expect(SettingsReset.moduleKept.contains(ScaleSettings.legacyCalibrations.name))
        for retired in ScaleSettings.retiredKeys { #expect(!SettingsReset.kept.contains(retired), "\(retired)") }
    }

    /// "Reset All Settings" must keep the v3 calibration.
    @Test func theV3CalibrationKeyIsKeptOnReset() {
        #expect(SettingsReset.moduleKept.contains(ScaleSettings.calibrations.name))
    }
}
