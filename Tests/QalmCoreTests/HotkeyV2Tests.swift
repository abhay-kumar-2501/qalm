import Foundation
import Testing
@testable import QalmCore

private let co: ModifierSet = [.control, .option]
private let coc: ModifierSet = [.control, .option, .command]

/// The v2 defaults of spec 2.1, as owners will declare them.
private let v2Defaults: [(id: HotkeyID, feature: FeatureID, combo: KeyCombo?)] = [
    ("launcher.toggle", .launcher, .k(KeyCode.space, co)),
    ("claude.invoke", .claude, .k(KeyCode.a, co)),
    ("claude.chat", .claude, nil),
    ("claude.selection", .claude, nil),
    ("clipboard.history", .clipboard, .k(KeyCode.v, co)),
    ("windows.switcher", .windows, .k(KeyCode.tab, co)),
    ("windows.switcherBack", .windows, .k(KeyCode.tab, [.control, .option, .shift])),
    ("telemetry.dashboard", .telemetry, .k(KeyCode.d, co)),
    ("scale.toggle", .scale, .k(KeyCode.s, co)),
    ("autopilot.panel", .autopilot, .k(KeyCode.p, co)),
    ("windows.leftHalf", .windows, .k(KeyCode.leftArrow, co)),
    ("windows.rightHalf", .windows, .k(KeyCode.rightArrow, co)),
    ("windows.topHalf", .windows, .k(KeyCode.upArrow, co)),
    ("windows.bottomHalf", .windows, .k(KeyCode.downArrow, co)),
    ("windows.maximize", .windows, .k(KeyCode.returnKey, co)),
    ("windows.center", .windows, .k(KeyCode.c, co)),
    ("windows.firstThird", .windows, nil),
    ("windows.topLeft", .windows, nil),
    ("windows.nextDisplay", .windows, nil),
]

@MainActor @Suite struct HotkeyV2Tests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    let registrar = FakeRegistrar()

    func makeCenter(system: [SystemShortcut] = []) -> HotkeyCenter {
        HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(entries: system),
                     registrar: registrar, observeWorkspace: false)
    }

    func declareV2(_ center: HotkeyCenter) {
        for d in v2Defaults {
            center.declare(HotkeyDescriptor(id: d.id, title: d.id.rawValue, feature: d.feature, defaultCombo: d.combo)) {}
        }
    }

    // MARK: Defaults

    @Test func allFourteenV2DefaultsAreActive() {
        settings.set(.featureEnabled(.autopilot), true)   // background tasks start off; this checks every default key
        let center = makeCenter()
        declareV2(center)
        let bound = center.all.filter { $0.descriptor.defaultCombo != nil }
        #expect(bound.count == 14)
        for row in bound { #expect(row.state == .active(row.descriptor.defaultCombo!), "\(row.descriptor.id)") }
        #expect(registrar.registered.count == 14)
    }

    @Test func theBackgroundTasksShortcutIsOffUntilTheFeatureIsSwitchedOn() {
        let center = makeCenter()
        declareV2(center)
        let row = center.all.first { $0.descriptor.id == "autopilot.panel" }
        #expect(row?.state == .featureDisabled(row?.descriptor.defaultCombo))
        settings.set(.featureEnabled(.autopilot), true)
        #expect(center.state(of: "autopilot.panel") == .active(row!.descriptor.defaultCombo!))
    }

    // MARK: Pass-through (2.4)

    @Test func passthroughSuspendsOnlyThatHotkeyInThatApp() {
        let center = makeCenter()
        declareV2(center)
        #expect(settings.get(.hotkeyPassthrough) == ["clipboard.history": ["com.microsoft.Excel"]])
        center.frontmostApplicationChanged(bundleID: "com.microsoft.Excel")
        #expect(center.state(of: "clipboard.history") == .suspended(.k(KeyCode.v, co)))
        #expect(center.state(of: "launcher.toggle") == .active(.k(KeyCode.space, co)))
        #expect(!registrar.registered.values.contains(.k(KeyCode.v, co)))
        center.frontmostApplicationChanged(bundleID: "com.apple.Safari")
        #expect(center.state(of: "clipboard.history") == .active(.k(KeyCode.v, co)))
        #expect(registrar.registered.values.contains(.k(KeyCode.v, co)))
    }

    @Test func passthroughSettingChangeAppliesAtOnce() {
        let center = makeCenter()
        declareV2(center)
        center.frontmostApplicationChanged(bundleID: "com.jetbrains.intellij")
        #expect(center.state(of: "telemetry.dashboard") == .active(.k(KeyCode.d, co)))
        settings.set(.hotkeyPassthrough, ["telemetry.dashboard": ["com.jetbrains.intellij"]])
        #expect(center.state(of: "telemetry.dashboard") == .suspended(.k(KeyCode.d, co)))
        #expect(center.state(of: "clipboard.history") == .active(.k(KeyCode.v, co)))
    }

    @Test func appSwitchWithoutPassthroughChangeDoesNotRevalidate() {
        let center = makeCenter()
        declareV2(center)
        let before = registrar.registerCalls
        center.frontmostApplicationChanged(bundleID: "com.apple.Safari")
        center.frontmostApplicationChanged(bundleID: "com.apple.Notes")
        #expect(registrar.registerCalls == before)
        _ = center
    }

    // MARK: Two-pass claiming (2.8 step 3; acceptance 2.9 item 2)

    @Test func userOverrideBeatsANewDefault() {
        // v1 user moved the clipboard to ⌃⌥S, which is now scale.toggle's default.
        settings.set(.hotkeyBindings, ["clipboard.history": .k(KeyCode.s, co)])
        let center = makeCenter()
        declareV2(center)
        #expect(center.state(of: "clipboard.history") == .active(.k(KeyCode.s, co)))
        #expect(center.state(of: "scale.toggle") == .conflict(.k(KeyCode.s, co), .duplicateInQalm("clipboard.history")))
    }

    @Test func overrideDeclaredLaterStillWins() {
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "a.first", title: "", feature: .launcher, defaultCombo: .k(KeyCode.g, co))) {}
        settings.set(.hotkeyBindings, ["b.second": .k(KeyCode.g, co)])
        center.declare(HotkeyDescriptor(id: "b.second", title: "", feature: .windows, defaultCombo: nil)) {}
        #expect(center.state(of: "b.second") == .active(.k(KeyCode.g, co)))
        #expect(center.state(of: "a.first") == .conflict(.k(KeyCode.g, co), .duplicateInQalm("b.second")))
    }

    @Test func nullOverrideStaysUnbound() {
        settings.set(.hotkeyBindings, ["windows.center": KeyCombo?.none])
        let center = makeCenter()
        declareV2(center)
        #expect(center.state(of: "windows.center") == .unbound)
    }

    // MARK: Migration (2.8)

    @Test func migrationOfEmptyOverrides() {
        let r = HotkeyMigration.run(bindings: [:], fromVersion: 1)
        #expect(r.bindings.isEmpty && r.backup == [:] && r.version == 2 && r.migratedFromV1)
    }

    @Test func migrationKeepsOverridesIncludingNull() {
        let old: [String: KeyCombo?] = ["windows.firstThird": .k(KeyCode.d, co),        // default changed (now unbound)
                                        "launcher.toggle": .k(KeyCode.space, co),       // equals the new default
                                        "windows.center": KeyCombo?.none]                  // unbound
        let r = HotkeyMigration.run(bindings: old, fromVersion: 1)
        #expect(r.bindings == old)
        #expect(r.backup == old)
        #expect(r.bindings["windows.center"] == .some(nil))
    }

    @Test func migrationIsANoOpAtVersionTwo() {
        let r = HotkeyMigration.run(bindings: ["x": .k(KeyCode.a, co)], fromVersion: 2)
        #expect(r.backup == nil && !r.migratedFromV1 && r.version == 2)
    }

    @Test func versionAndBackupWrittenOnce() {
        settings.set(.hotkeyBindings, ["clipboard.history": .k(KeyCode.s, co)])
        let first = HotkeyMigration.migrateIfNeeded(settings: settings, isExistingInstall: true)
        #expect(first.migratedFromV1)
        #expect(settings.get(.hotkeySchemaVersion) == 2)
        #expect(settings.get(.hotkeyBindingsV1Backup) == ["clipboard.history": .k(KeyCode.s, co)])
        // A later change and a second launch: no second migration, the backup is untouched.
        settings.set(.hotkeyBindings, [:])
        let second = HotkeyMigration.migrateIfNeeded(settings: settings, isExistingInstall: true)
        #expect(!second.migratedFromV1)
        #expect(settings.get(.hotkeyBindings).isEmpty)
        #expect(settings.get(.hotkeyBindingsV1Backup) == ["clipboard.history": .k(KeyCode.s, co)])
    }

    @Test func freshInstallWritesVersionTwoWithoutBackup() {
        let r = HotkeyMigration.migrateIfNeeded(settings: settings, isExistingInstall: false)
        #expect(!r.migratedFromV1)
        #expect(settings.get(.hotkeySchemaVersion) == 2)
        #expect(settings.get(.hotkeyBindingsV1Backup) == nil)
    }

    @Test func migrationPersistsThroughTheStore() {
        let url = makeTempDirectory().appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: url)
        store.set(.hotkeyBindings, ["windows.center": KeyCombo?.none])
        HotkeyMigration.migrateIfNeeded(settings: store, isExistingInstall: true)
        store.flush()
        let reopened = SettingsStore(fileURL: url)
        #expect(reopened.get(.hotkeySchemaVersion) == 2)
        #expect(reopened.get(.hotkeyBindingsV1Backup) == ["windows.center": KeyCombo?.none])
    }

    // MARK: Presets (2.8 steps 5 and 6)

    @Test func legacyPresetRoundTrip() {
        let center = makeCenter()
        declareV2(center)
        center.applyPreset(.v1Legacy)
        #expect(center.state(of: "launcher.toggle") == .active(.k(KeyCode.space, coc)))
        #expect(center.state(of: "clipboard.history") == .active(.k(KeyCode.v, coc)))
        #expect(center.state(of: "windows.firstThird") == .active(.k(KeyCode.d, co)))
        #expect(center.state(of: "windows.topLeft") == .active(.k(KeyCode.u, co)))
        #expect(center.state(of: "claude.chat") == .active(.k(KeyCode.c, coc)))
        #expect(center.state(of: "telemetry.dashboard") == .unbound)          // ⌃⌥D is first third again
        #expect(center.state(of: "claude.invoke") == .active(.k(KeyCode.a, co)))  // no collision: stays
        #expect(center.state(of: "scale.toggle") == .active(.k(KeyCode.s, co)))
        #expect(center.conflicts.isEmpty)
        center.applyPreset(.v2)
        #expect(settings.get(.hotkeyBindings).isEmpty)
        #expect(center.state(of: "launcher.toggle") == .active(.k(KeyCode.space, co)))
        #expect(center.state(of: "telemetry.dashboard") == .active(.k(KeyCode.d, co)))
        #expect(center.state(of: "windows.firstThird") == .unbound)
    }

    @Test func legacyTableHasTheTwentyOneV1Bindings() {
        #expect(HotkeyPreset.v1Defaults.count == 21)
        #expect(Set(HotkeyPreset.v1Defaults.values).count == 21)
        for combo in HotkeyPreset.v1Defaults.values {
            #expect(SystemShortcutTable.reservedName(for: combo) == nil, "\(combo)")
        }
    }
}

@MainActor @Suite struct InputSourceWatcherTests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    let registrar = FakeRegistrar()
    let notices = RecordingNoticePresenter()
    let navigation = NoAppNavigation()
    let notifications = NotificationCenter()
    let system = SystemShortcutSwitch()

    static let selectNextSource = SystemShortcut(keyCode: 49, carbonModifiers: ModifierSet([.control, .option]).carbonFlags, enabled: true)

    func make() -> (HotkeyCenter, InputSourceWatcher) {
        let center = HotkeyCenter(settings: settings, systemShortcuts: system, registrar: registrar, observeWorkspace: false)
        center.declare(HotkeyDescriptor(id: "launcher.toggle", title: "Command Bar", feature: .launcher,
                                        defaultCombo: InputSourceWatcher.inputSourceCombo)) {}
        let navigation = self.navigation
        let watcher = InputSourceWatcher(hotkeys: center, settings: settings, notices: notices,
                                         navigator: { navigation }, revalidate: { center.revalidateAll() },
                                         center: notifications)
        return (center, watcher)
    }

    @Test func secondInputSourceGivesTheKeyBackAndNoticesOnce() {
        let (center, watcher) = make()
        watcher.start()
        #expect(center.state(of: "launcher.toggle") == .active(InputSourceWatcher.inputSourceCombo))
        #expect(notices.shown.isEmpty)

        system.entries = [Self.selectNextSource]
        notifications.post(name: InputSourceWatcher.enabledSourcesChanged, object: nil)
        #expect(watcher.isInConflict)
        #expect(registrar.registered.isEmpty)                      // macOS gets the key
        #expect(notices.shown.map(\.id) == [InputSourceWatcher.noticeID])

        // Another notification in the same episode: no second notice.
        notifications.post(name: InputSourceWatcher.selectedSourceChanged, object: nil)
        center.revalidateAll()
        #expect(notices.shown.count == 1)

        // Source removed: conflict clears, the default registers again, the episode ends.
        system.entries = []
        notifications.post(name: InputSourceWatcher.enabledSourcesChanged, object: nil)
        #expect(center.state(of: "launcher.toggle") == .active(InputSourceWatcher.inputSourceCombo))
        #expect(!settings.get(.hotkeyInputSourceNoticeShown))
        #expect(notices.dismissed == [InputSourceWatcher.noticeID])

        // A new episode notices again.
        system.entries = [Self.selectNextSource]
        watcher.inputSourcesChanged()
        #expect(notices.shown.count == 2)
        watcher.stop()
    }

    @Test func useFallbackRebindsOnlyOnClick() {
        let (center, watcher) = make()
        system.entries = [Self.selectNextSource]
        watcher.start()
        #expect(watcher.isInConflict)
        #expect(settings.get(.hotkeyBindings).isEmpty)              // never rebinds by itself
        notices.click("useFallback", in: InputSourceWatcher.noticeID)
        #expect(center.state(of: "launcher.toggle") == .active(InputSourceWatcher.fallbackCombo))
        #expect(!watcher.isInConflict)
        watcher.stop()
    }

    @Test func chooseAnotherOpensShortcuts() {
        let (_, watcher) = make()
        system.entries = [Self.selectNextSource]
        watcher.start()
        notices.click("choose", in: InputSourceWatcher.noticeID)
        #expect(navigation.settingsRequests == [.shortcuts])
        watcher.stop()
    }

    @Test func aFallbackThatIsTakenTooOpensShortcuts() {
        let (center, watcher) = make()
        registrar.refused[InputSourceWatcher.fallbackCombo] = -9878
        system.entries = [Self.selectNextSource]
        watcher.start()
        notices.click("useFallback", in: InputSourceWatcher.noticeID)
        #expect(center.state(of: "launcher.toggle").isConflict)
        #expect(navigation.settingsRequests == [.shortcuts])      // never silently left without a key
        watcher.stop()
    }

    @Test func stopRemovesTheListeners() {
        let (center, watcher) = make()
        watcher.start()
        watcher.stop()
        #expect(!watcher.isRunning)
        system.entries = [Self.selectNextSource]
        notifications.post(name: InputSourceWatcher.enabledSourcesChanged, object: nil)
        #expect(center.state(of: "launcher.toggle") == .active(InputSourceWatcher.inputSourceCombo))
        #expect(notices.shown.isEmpty)
    }
}

/// A system shortcut table the test can change between calls.
final class SystemShortcutSwitch: SystemShortcutProviding, @unchecked Sendable {
    var entries: [SystemShortcut] = []
    func symbolicHotKeys() -> [SystemShortcut] { entries }
}

/// Audit fixes: shortcuts are never lost, and the recorder can capture any combo.
@MainActor @Suite struct HotkeyKeepingTests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    let registrar = FakeRegistrar()

    func makeCenter() -> HotkeyCenter {
        let center = HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                  registrar: registrar, observeWorkspace: false)
        for d in v2Defaults {
            center.declare(HotkeyDescriptor(id: d.id, title: d.id.rawValue, feature: d.feature, defaultCombo: d.combo)) {}
        }
        return center
    }

    // ST-1
    @Test func resetAllSettingsReleasesCustomKeysAndRegistersTheDefaults() {
        let center = makeCenter()
        let custom = KeyCombo.k(KeyCode.k, coc)
        center.rebind("launcher.toggle", to: custom)
        #expect(center.state(of: "launcher.toggle") == .active(custom))
        settings.resetAll()
        #expect(center.state(of: "launcher.toggle") == .active(.k(KeyCode.space, co)))
        #expect(!registrar.registered.values.contains(custom))
        #expect(registrar.registered.values.contains(.k(KeyCode.space, co)))
    }

    @Test func anOverrideWrittenElsewhereTakesEffectAtOnce() {
        let center = makeCenter()
        settings.set(.hotkeyBindings, ["clipboard.history": KeyCombo?.none])
        #expect(center.state(of: "clipboard.history") == .unbound)
        #expect(!registrar.registered.values.contains(.k(KeyCode.v, co)))
    }

    // ST-2
    @Test func theV1LayoutKeepsAV1UsersCustomKeys() {
        let custom = KeyCombo.k(KeyCode.b, coc)
        settings.set(.hotkeyBindingsV1Backup, ["clipboard.history": custom, "windows.center": KeyCombo?.none])
        let center = makeCenter()
        center.applyPreset(.v1Legacy)
        #expect(center.state(of: "clipboard.history") == .active(custom))       // not back to ⌃⌥⌘V
        #expect(center.state(of: "windows.center") == .unbound)                 // cleared stays cleared
        #expect(center.state(of: "launcher.toggle") == .active(.k(KeyCode.space, coc)))   // v1 default
        #expect(center.state(of: "telemetry.dashboard") == .unbound)            // ⌃⌥D is first third again
        #expect(center.conflicts.isEmpty)
    }

    @Test func aNewDefaultOnAV1CustomKeyIsUnbound() {
        // The v1 user put first third on ⌃⌥S, the new Scale default.
        let backup: [String: KeyCombo?] = ["windows.firstThird": .k(KeyCode.s, co)]
        let declared = v2Defaults.map { HotkeyDescriptor(id: $0.id, title: "", feature: $0.feature, defaultCombo: $0.combo) }
        let result = HotkeyPreset.v1Legacy.overrides(declared: declared, v1Backup: backup)
        #expect(result["windows.firstThird"] == .some(.k(KeyCode.s, co)))
        #expect(result["scale.toggle"] == .some(nil))
        #expect(HotkeyPreset.v1Legacy.overrides(declared: declared, v1Backup: nil)["scale.toggle"] == nil)
    }

    // MB-1
    @Test func suspendAllReleasesEveryKeyAndResumeRestoresThem() {
        settings.set(.featureEnabled(.autopilot), true)
        let center = makeCenter()
        var fired = 0
        center.declare(HotkeyDescriptor(id: "launcher.toggle", title: "Command bar", feature: .launcher,
                                        defaultCombo: .k(KeyCode.space, co))) { fired += 1 }
        let registered = registrar.registered
        let states = center.all.map(\.state)
        #expect(registered.count == 14)

        center.suspendAll()
        #expect(registrar.registered.isEmpty)                  // the recorder gets every key press
        #expect(center.all.map(\.state) == states)             // Settings shows no change
        registrar.press(.k(KeyCode.space, co))
        #expect(fired == 0)
        // The combo this hotkey already has can be typed into its own recorder.
        #expect(center.validate(.k(KeyCode.space, co), for: "launcher.toggle") == nil)
        #expect(center.validate(.k(KeyCode.v, co), for: "launcher.toggle") == .duplicateInQalm("clipboard.history"))
        center.suspendAll()                                    // twice is the same as once

        center.resumeAll()
        #expect(registrar.registered == registered)
        registrar.press(.k(KeyCode.space, co))
        #expect(fired == 1)
    }

    @Test func aChangeWhileSuspendedRegistersOnlyOnResume() {
        let center = makeCenter()
        center.suspendAll()
        let custom = KeyCombo.k(KeyCode.k, coc)
        #expect(center.rebind("launcher.toggle", to: custom) == .active(custom))
        #expect(registrar.registered.isEmpty)
        center.resumeAll()
        #expect(registrar.registered.values.contains(custom))
        #expect(!registrar.registered.values.contains(.k(KeyCode.space, co)))
    }

    @Test func aKeyAnotherAppHoldsKeepsItsWarningWhileRecording() {
        registrar.refused[.k(KeyCode.space, co)] = -9878
        let center = makeCenter()
        #expect(center.state(of: "launcher.toggle") == .conflict(.k(KeyCode.space, co), .registrationFailed(osStatus: -9878)))
        let states = center.all.map(\.state)
        var changes = 0
        let token = center.observeStates { _, _ in changes += 1 }
        center.suspendAll()
        #expect(center.all.map(\.state) == states)            // the warning stays while recording
        center.resumeAll()
        #expect(center.all.map(\.state) == states)
        #expect(changes == 0)                                  // no flicker, no repeated log or alerts
        token.cancel()
    }

    // Review: the user's own v1 choice beats a v1 default on the same key.
    @Test func aV1BackupKeyBeatsTheV1DefaultOnThatKey() {
        // The v1 user moved center to ⌃⌥D, first third's v1 default.
        let backup: [String: KeyCombo?] = ["windows.center": .k(KeyCode.d, co)]
        let declared = v2Defaults.map { HotkeyDescriptor(id: $0.id, title: "", feature: $0.feature, defaultCombo: $0.combo) }
        let result = HotkeyPreset.v1Legacy.overrides(declared: declared, v1Backup: backup)
        #expect(result["windows.center"] == .some(.k(KeyCode.d, co)))
        #expect(result["windows.firstThird"] == .some(nil))
        settings.set(.hotkeyBindingsV1Backup, backup)
        let center = makeCenter()
        center.applyPreset(.v1Legacy)
        #expect(center.state(of: "windows.center") == .active(.k(KeyCode.d, co)))
        #expect(center.conflicts.isEmpty)
    }

    // Review: a settings file that can't be read is never migrated.
    @Test func anUnreadableSettingsFileIsNotMigrated() throws {
        let url = makeTempDirectory().appendingPathComponent("settings.json")
        try Data(#"{"hotkeys.bindings": {}}"#.utf8).write(to: url)
        let store = SettingsStore(fileURL: url, readFile: { _ in throw CocoaError(.fileReadNoPermission) })
        #expect(store.writesBlocked)
        let r = HotkeyMigration.migrateIfNeeded(settings: store, isExistingInstall: true)
        #expect(!r.migratedFromV1)                             // so no v2 notice either
        #expect(store.get(.hotkeySchemaVersion) == nil)
        #expect(store.get(.hotkeyBindingsV1Backup) == nil)
    }

    // ST-21
    @Test func aRefusedRegistrationIsExplainedWithoutAnErrorCode() {
        let text = HotkeyConflict.registrationFailed(osStatus: -9878).message
        #expect(text == "Another app is already using this shortcut")
        #expect(!text.contains("9878") && !text.contains("error"))
        #expect(HotkeyConflict.registrationFailed(osStatus: -9878).logDescription.contains("-9878"))
    }

    // ST-36
    @Test func conflictsAreAnnouncedWithQalmsOwnNotice() {
        #expect(ShortcutConflictNotice.make(count: 0) {} == nil)
        let one = ShortcutConflictNotice.make(count: 1) {}
        #expect(one?.message == "1 shortcut is off because something else on this Mac uses it.")
        final class Opened: @unchecked Sendable { var count = 0 }
        let opened = Opened()
        let two = ShortcutConflictNotice.make(count: 2) { opened.count += 1 }
        #expect(two?.message.hasPrefix("2 shortcuts are off") == true)
        two?.actions.first { $0.role == .primary }?.run()
        #expect(opened.count == 1)
    }
}
