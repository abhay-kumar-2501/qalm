import Foundation
import QalmCore

// Setting keys of the launcher (v2 sections 10.13, 10.14, 10.16, 10.17; design spec 10).

extension SettingKey where Value == Bool {
    /// `launcher.currency.enabled`, default off: no request is ever made while it is off (spec 3.11).
    static var launcherCurrencyEnabled: SettingKey<Bool> { SettingKey<Bool>("launcher.currency.enabled", default: false) }
}

extension SettingKey where Value == [String] {
    /// Extra script folders (10.13), as absolute or `~` paths. The default folder is always scanned.
    static var launcherScriptFolders: SettingKey<[String]> { SettingKey<[String]>("launcher.scriptFolders", default: []) }
    /// Emoji and symbol recents, most recent first (10.16).
    static var launcherEmojiRecents: SettingKey<[String]> { SettingKey<[String]>("launcher.emojiRecents", default: []) }
    /// `launcher.currency.pinned`: currencies offered as "Copy as …" alternates (spec 3.11).
    static var launcherCurrencyPinned: SettingKey<[String]> {
        SettingKey<[String]>("launcher.currency.pinned", default: ["USD", "EUR", "GBP", "INR", "JPY"])
    }
}

extension SettingKey where Value == [String: String] {
    /// SHA-256 of each script's content as of its last confirmed run, by path (10.13).
    static var launcherScriptHashes: SettingKey<[String: String]> {
        SettingKey<[String: String]>("launcher.scriptHashes", default: [:])
    }
}

extension SettingKey where Value == [Quicklink] {
    /// Quicklinks (10.14). Four examples ship switched off.
    static var launcherQuicklinks: SettingKey<[Quicklink]> {
        SettingKey<[Quicklink]>("launcher.quicklinks", default: Quicklink.examples)
    }
}

extension SettingKey where Value == [CalcHistoryEntry] {
    /// The last 50 calculator and unit results, newest first (10.17).
    static var launcherCalcHistory: SettingKey<[CalcHistoryEntry]> {
        SettingKey<[CalcHistoryEntry]>("launcher.calcHistory", default: [])
    }
}

/// A query starting with `:` belongs to emoji search, one starting with `=` to the calculator
/// history; like `?`, other providers stay out of them.
func isReservedPrefixQuery(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("?") || trimmed.hasPrefix(":") || trimmed.hasPrefix("=")
}
