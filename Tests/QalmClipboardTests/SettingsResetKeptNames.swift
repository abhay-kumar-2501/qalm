import QalmCore
import Testing
@testable import QalmClipboard

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        for key in [ClipboardFeature.excludedBundleIDsKey.name, ClipboardFeature.pausedKey.name, ClipboardFeature.maxAgeDaysKey.name] {
            #expect(SettingsReset.moduleKept.contains(key), "\(key)")
        }
    }
}
