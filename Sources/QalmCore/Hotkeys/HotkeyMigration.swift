import Foundation

public extension SettingKey where Value == Int? {
    /// `hotkeys.schemaVersion` (v2 spec 2.8). Absent on a v1 install; a fresh v2 install writes 2.
    static var hotkeySchemaVersion: SettingKey<Int?> { SettingKey<Int?>("hotkeys.schemaVersion", default: nil) }
}

public extension SettingKey where Value == [String: KeyCombo?]? {
    /// `hotkeys.bindings.v1`: the v1 overrides as they were before the 1 → 2 migration (backup).
    static var hotkeyBindingsV1Backup: SettingKey<[String: KeyCombo?]?> {
        SettingKey<[String: KeyCombo?]?>("hotkeys.bindings.v1", default: nil)
    }
}

/// Moving a v1 install's hotkey bindings to v2 (spec 2.8).
///
/// v1 persists only overrides; defaults live in code. So the migration keeps every override
/// exactly as it is (including `null`, "unbound") and backs the dictionary up; `HotkeyCenter`'s
/// two-pass claiming then lets each override beat any new default that collides with it.
public enum HotkeyMigration {
    public static let currentVersion = 2

    public struct Result: Equatable, Sendable {
        /// The overrides to keep in `hotkeys.bindings`.
        public var bindings: [String: KeyCombo?]
        /// What to store in `hotkeys.bindings.v1`, if a backup is due.
        public var backup: [String: KeyCombo?]?
        /// The schema version to write.
        public var version: Int
        /// True when a v1 → v2 migration ran (the shell then shows the one-time v2 notice).
        public var migratedFromV1: Bool
    }

    /// Pure migration step. Versions at or above `currentVersion` pass through unchanged.
    public static func run(bindings: [String: KeyCombo?], fromVersion: Int) -> Result {
        guard fromVersion < currentVersion else {
            return Result(bindings: bindings, backup: nil, version: fromVersion, migratedFromV1: false)
        }
        // 1 → 2: keep every override as is, back the dictionary up.
        return Result(bindings: bindings, backup: bindings, version: currentVersion, migratedFromV1: true)
    }

    /// The shell's entry point, called before any feature declares hotkeys.
    ///
    /// - Parameter isExistingInstall: true when `settings.json` existed before this launch or
    ///   onboarding was completed; with no stored schema version that means version 1.
    /// - Returns: the result applied. Writes the version once; writes the backup only if none exists.
    @MainActor @discardableResult
    public static func migrateIfNeeded(settings: any SettingsStoring, isExistingInstall: Bool) -> Result {
        let stored = settings.get(.hotkeySchemaVersion)
        // settings.json is there but wasn't loaded: the real bindings and version are unknown, so
        // nothing is migrated (and no v2 notice) until a launch that can read it.
        if let store = settings as? SettingsStore, store.writesBlocked {
            return Result(bindings: settings.get(.hotkeyBindings), backup: nil,
                          version: stored ?? currentVersion, migratedFromV1: false)
        }
        let fromVersion = stored ?? (isExistingInstall ? 1 : currentVersion)
        let result = run(bindings: settings.get(.hotkeyBindings), fromVersion: fromVersion)
        if let backup = result.backup, settings.get(.hotkeyBindingsV1Backup) == nil {
            settings.set(.hotkeyBindingsV1Backup, backup)
        }
        if result.bindings != settings.get(.hotkeyBindings) { settings.set(.hotkeyBindings, result.bindings) }
        if stored != result.version { settings.set(.hotkeySchemaVersion, result.version) }
        return result
    }
}

/// The Settings > Shortcuts presets (spec 2.8 step 6). Choosing one replaces all overrides.
public enum HotkeyPreset: String, Sendable, CaseIterable, Identifiable {
    /// "qalm v2 (⌃⌥ + key)": no overrides, every hotkey on its v2 default.
    case v2
    /// "v1 layout": the v1 defaults as explicit overrides; new hotkeys whose default collides with
    /// a v1 key are unbound (so ⌃⌥D stays first third and `telemetry.dashboard` has no key).
    case v1Legacy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .v2: "qalm v2 (⌃⌥ + key)"
        case .v1Legacy: "v1 layout"
        }
    }

    private static let co: ModifierSet = [.control, .option]
    private static let coc: ModifierSet = [.control, .option, .command]

    /// v1's 21 default bindings (v1 spec 4.2; v2 spec 2.1 "v1 default" column).
    public static let v1Defaults: [String: KeyCombo] = [
        "launcher.toggle": KeyCombo(keyCode: KeyCode.space, modifiers: coc),
        "clipboard.history": KeyCombo(keyCode: KeyCode.v, modifiers: coc),
        "claude.chat": KeyCombo(keyCode: KeyCode.c, modifiers: coc),
        "claude.selection": KeyCombo(keyCode: KeyCode.a, modifiers: coc),
        "windows.switcher": KeyCombo(keyCode: KeyCode.tab, modifiers: co),
        "windows.switcherBack": KeyCombo(keyCode: KeyCode.tab, modifiers: [.control, .option, .shift]),
        "windows.leftHalf": KeyCombo(keyCode: KeyCode.leftArrow, modifiers: co),
        "windows.rightHalf": KeyCombo(keyCode: KeyCode.rightArrow, modifiers: co),
        "windows.topHalf": KeyCombo(keyCode: KeyCode.upArrow, modifiers: co),
        "windows.bottomHalf": KeyCombo(keyCode: KeyCode.downArrow, modifiers: co),
        "windows.maximize": KeyCombo(keyCode: KeyCode.returnKey, modifiers: co),
        "windows.center": KeyCombo(keyCode: KeyCode.c, modifiers: co),
        "windows.topLeft": KeyCombo(keyCode: KeyCode.u, modifiers: co),
        "windows.topRight": KeyCombo(keyCode: KeyCode.i, modifiers: co),
        "windows.bottomLeft": KeyCombo(keyCode: KeyCode.j, modifiers: co),
        "windows.bottomRight": KeyCombo(keyCode: KeyCode.k, modifiers: co),
        "windows.firstThird": KeyCombo(keyCode: KeyCode.d, modifiers: co),
        "windows.centerThird": KeyCombo(keyCode: KeyCode.f, modifiers: co),
        "windows.lastThird": KeyCombo(keyCode: KeyCode.g, modifiers: co),
        "windows.nextDisplay": KeyCombo(keyCode: KeyCode.rightArrow, modifiers: coc),
        "windows.previousDisplay": KeyCombo(keyCode: KeyCode.leftArrow, modifiers: coc),
    ]

    /// The complete `hotkeys.bindings` for this preset, given the hotkeys declared now.
    ///
    /// - Parameter v1Backup: the overrides a v1 user had (`hotkeys.bindings.v1`). The v1 layout
    ///   puts them on top of the v1 defaults, so "Keep my v1 shortcuts" keeps their custom keys,
    ///   including the ones they cleared.
    public func overrides(declared: [HotkeyDescriptor], v1Backup: [String: KeyCombo?]? = nil) -> [String: KeyCombo?] {
        switch self {
        case .v2:
            return [:]
        case .v1Legacy:
            let backup = v1Backup ?? [:]
            var result: [String: KeyCombo?] = Self.v1Defaults.mapValues { .some($0) }
            for (id, combo) in backup { result[id] = .some(combo) }   // `.some(nil)` keeps "unbound"
            // A v1 default on a key the user gave another hotkey is unbound: their choice wins.
            let chosen = Set(backup.values.compactMap { $0 })
            for (id, combo) in Self.v1Defaults where backup.index(forKey: id) == nil && chosen.contains(combo) {
                result[id] = .some(nil)
            }
            let v1Combos = Set(result.values.compactMap { $0 })
            for descriptor in declared where result.index(forKey: descriptor.id.rawValue) == nil {
                if let combo = descriptor.defaultCombo, v1Combos.contains(combo) {
                    result[descriptor.id.rawValue] = .some(nil)    // collides with a v1 key: unbound
                }
            }
            return result
        }
    }
}
