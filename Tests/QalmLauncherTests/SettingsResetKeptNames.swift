import QalmCore
import Testing
@testable import QalmLauncher

/// "Reset All Settings" keeps these names (QalmCore lists them by name). They must stay the real keys.
@MainActor @Suite struct SettingsResetKeptNames {
    @Test func theNamesQalmCoreKeepsAreThisModulesKeys() {
        let names = [SettingKey<[Quicklink]>.launcherQuicklinks.name, SettingKey<[CalcHistoryEntry]>.launcherCalcHistory.name,
                     SettingKey<[String]>.launcherEmojiRecents.name, SettingKey<[String]>.launcherCurrencyPinned.name,
                     SettingKey<[String]>.launcherScriptFolders.name, SettingKey<[String: String]>.launcherScriptHashes.name]
        for key in names { #expect(SettingsReset.moduleKept.contains(key), "\(key)") }
    }
}
