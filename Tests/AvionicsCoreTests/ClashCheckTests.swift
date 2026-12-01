import Foundation
import Testing
@testable import AvionicsCore

@MainActor @Suite struct ClashCheckTests {
    let settings: SettingsStore
    let registrar = FakeRegistrar()

    init() {
        settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    }

    func makeCenter(system: [SystemShortcut] = []) -> HotkeyCenter {
        HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(entries: system),
                     registrar: registrar, observeWorkspace: false)
    }

    static let barCombo = KeyCombo.k(49, [.control, .option, .command])   // ⌃⌥⌘Space
    static let leftHalf = KeyCombo.k(123, [.control, .option])            // ⌃⌥←

    func declare(_ center: HotkeyCenter, _ id: HotkeyID, _ feature: FeatureID, _ combo: KeyCombo?,
                 handler: @escaping @MainActor () -> Void = {}) {
        center.declare(HotkeyDescriptor(id: id, title: id.rawValue, feature: feature, defaultCombo: combo),
                       handler: handler)
    }

    // MARK: Step 1: static table

    @Test func reserveListRules() {
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.a, [])) != nil)                 // no modifier
        #expect(SystemShortcutTable.reservedName(for: .k(103, [])) != nil)                       // F11
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.a, [.shift])) != nil)           // shift only
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.c, [.command])) != nil)         // ⌘C
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.q, [.command])) != nil)         // ⌘Q
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.v, [.command, .shift])) != nil) // ⌘⇧V
        #expect(SystemShortcutTable.reservedName(for: .k(50, [.command])) != nil)                // ⌘`
        #expect(SystemShortcutTable.reservedName(for: .k(20, [.command, .shift])) != nil)        // ⌘⇧3
        #expect(SystemShortcutTable.reservedName(for: .k(20, [.control, .command, .shift])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.space, [.command])) == "Spotlight")
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.space, [.command, .option])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.space, [.control, .command])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.tab, [.command])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.tab, [.control])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.leftArrow, [.control])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.upArrow, [.control])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.q, [.control, .command])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.escape, [.option, .command])) != nil)
        #expect(SystemShortcutTable.reservedName(for: .k(KeyCode.space, [.option])) != nil)
    }

    @Test func allSpecDefaultsPassStepOne() {
        let defaults: [KeyCombo] = [
            .k(49, [.control, .option, .command]), .k(8, [.control, .option, .command]),
            .k(0, [.control, .option, .command]), .k(9, [.control, .option, .command]),
            .k(48, [.control, .option]), .k(48, [.control, .option, .shift]),
            .k(123, [.control, .option]), .k(124, [.control, .option]), .k(126, [.control, .option]),
            .k(125, [.control, .option]), .k(32, [.control, .option]), .k(34, [.control, .option]),
            .k(38, [.control, .option]), .k(40, [.control, .option]), .k(2, [.control, .option]),
            .k(3, [.control, .option]), .k(5, [.control, .option]), .k(36, [.control, .option]),
            .k(8, [.control, .option]), .k(124, [.control, .option, .command]), .k(123, [.control, .option, .command]),
        ]
        for combo in defaults {
            #expect(SystemShortcutTable.reservedName(for: combo) == nil, "\(combo.displayString)")
        }
        #expect(Set(defaults).count == defaults.count, "defaults must not collide with each other")
    }

    @Test func validateReportsReserved() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center.validate(.k(KeyCode.space, [.command]), for: "launcher.toggle") == .reservedBySystem(name: "Spotlight"))
    }

    // MARK: Step 2: live system table

    @Test func enabledSystemShortcutIsAConflict() {
        // ⌃⌥Space as "next input source", enabled.
        let entry = SystemShortcut(keyCode: 49, carbonModifiers: 0x1000 | 0x800, enabled: true)
        let center = makeCenter(system: [entry])
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center.validate(.k(49, [.control, .option]), for: "launcher.toggle")
                == .systemShortcutEnabled(name: "Select next source in Input menu"))
    }

    @Test func disabledSystemShortcutIsNotAConflict() {
        let entry = SystemShortcut(keyCode: 49, carbonModifiers: 0x1000 | 0x800, enabled: false)
        let center = makeCenter(system: [entry])
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center.validate(.k(49, [.control, .option]), for: "launcher.toggle") == nil)
    }

    @Test func functionKeyFlagIgnoredForArrowsOnly() {
        // ⌃← with fn flag (as CopySymbolicHotKeys reports Spaces navigation).
        let arrow = SystemShortcut(keyCode: 123, carbonModifiers: 0x1000 | 0x800 | 0x20000, enabled: true)
        #expect(SystemShortcutTable.enabledShortcutMatches(.k(123, [.control, .option]), in: [arrow]))
        // F-key with fn flag also matches.
        let fkey = SystemShortcut(keyCode: 99, carbonModifiers: 0x1000 | 0x20000, enabled: true)
        #expect(SystemShortcutTable.enabledShortcutMatches(.k(99, [.control]), in: [fkey]))
        // A letter that needs Globe cannot clash with a Carbon hotkey.
        let globeLetter = SystemShortcut(keyCode: 3, carbonModifiers: 0x1000 | 0x20000, enabled: true)
        #expect(!SystemShortcutTable.enabledShortcutMatches(.k(3, [.control]), in: [globeLetter]))
        // Different modifiers do not match.
        #expect(!SystemShortcutTable.enabledShortcutMatches(.k(123, [.control, .option, .command]), in: [arrow]))
    }

    @Test func liveSystemTableConflictMarksStateAtDeclaration() {
        let entry = SystemShortcut(keyCode: 123, carbonModifiers: 0x1000 | 0x800 | 0x20000, enabled: true)
        let center = makeCenter(system: [entry])
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        #expect(center.state(of: "windows.leftHalf") == .conflict(Self.leftHalf, .systemShortcutEnabled(name: nil)))
        #expect(registrar.registered.isEmpty)
    }

    // MARK: Step 3: duplicates

    @Test func duplicateDefaultsLaterDeclarationLoses() {
        let center = makeCenter()
        declare(center, "windows.center", .windows, Self.leftHalf)
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        #expect(center.state(of: "windows.center") == .active(Self.leftHalf))
        #expect(center.state(of: "windows.leftHalf") == .conflict(Self.leftHalf, .duplicateInAvionics("windows.center")))
        #expect(registrar.registered.count == 1)
    }

    @Test func validateReportsDuplicate() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        #expect(center.validate(Self.barCombo, for: "windows.leftHalf") == .duplicateInAvionics("launcher.toggle"))
        #expect(center.validate(Self.barCombo, for: "launcher.toggle") == nil)
    }

    // MARK: Step 4: registration

    @Test func registrationFailureIsReported() {
        registrar.refused[Self.leftHalf] = -9878
        let center = makeCenter()
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        #expect(center.state(of: "windows.leftHalf") == .conflict(Self.leftHalf, .registrationFailed(osStatus: -9878)))
        #expect(center.validate(Self.leftHalf, for: "windows.leftHalf") == .registrationFailed(osStatus: -9878))
    }

    @Test func validateDryRunLeavesNothingRegistered() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        let before = registrar.registered
        #expect(center.validate(.k(KeyCode.k, [.control, .option, .command]), for: "launcher.toggle") == nil)
        #expect(registrar.registered == before)
    }

    @Test func orderOfChecksFirstHitWins() {
        // ⌘Space is reserved (step 1) and also enabled in the system table (step 2): step 1 wins.
        let entry = SystemShortcut(keyCode: 49, carbonModifiers: 0x100, enabled: true)
        registrar.refused[.k(49, [.command])] = -1
        let center = makeCenter(system: [entry])
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center.validate(.k(49, [.command]), for: "launcher.toggle") == .reservedBySystem(name: "Spotlight"))
    }

    // MARK: Rebinding, persistence, states

    @Test func rebindRefusesConflictAndKeepsOldBinding() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        let result = center.rebind("launcher.toggle", to: .k(KeyCode.tab, [.command]))
        guard case .conflict(_, .reservedBySystem) = result else {
            Issue.record("expected reserved conflict, got \(result)"); return
        }
        #expect(center.state(of: "launcher.toggle") == .active(Self.barCombo))
        #expect(settings.get(.hotkeyBindings).isEmpty)
    }

    @Test func rebindPersistsAndReregisters() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        let newCombo = KeyCombo.k(KeyCode.k, [.control, .option, .command])
        #expect(center.rebind("launcher.toggle", to: newCombo) == .active(newCombo))
        #expect(Array(registrar.registered.values) == [newCombo])
        #expect(settings.get(.hotkeyBindings)["launcher.toggle"] == .some(newCombo))

        // A new centre (relaunch) picks up the stored binding.
        let registrar2 = FakeRegistrar()
        let center2 = HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                   registrar: registrar2, observeWorkspace: false)
        declare(center2, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center2.state(of: "launcher.toggle") == .active(newCombo))
    }

    @Test func unbindAndResetToDefault() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        #expect(center.rebind("launcher.toggle", to: nil) == .unbound)
        #expect(registrar.registered.isEmpty)
        #expect(settings.get(.hotkeyBindings).keys.contains("launcher.toggle"))
        #expect(center.resetToDefault("launcher.toggle") == .active(Self.barCombo))
        #expect(settings.get(.hotkeyBindings).isEmpty)
    }

    @Test func rebindToDefaultClearsOverride() {
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        center.rebind("launcher.toggle", to: .k(KeyCode.k, [.control, .option, .command]))
        center.rebind("launcher.toggle", to: Self.barCombo)
        #expect(settings.get(.hotkeyBindings).isEmpty)
    }

    @Test func resolvingADuplicateActivatesTheOther() {
        let center = makeCenter()
        declare(center, "a.one", .windows, Self.leftHalf)
        declare(center, "a.two", .windows, Self.leftHalf)
        #expect(center.state(of: "a.two").isConflict)
        center.rebind("a.one", to: .k(KeyCode.j, [.control, .option]))
        #expect(center.state(of: "a.two") == .active(Self.leftHalf))
    }

    @Test func disablingFeatureUnregistersItsHotkeys() {
        let center = makeCenter()
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        var changes: [(HotkeyID, HotkeyState)] = []
        let token = center.observeStates { changes.append(($0, $1)) }
        settings.set(.featureEnabled(.windows), false)
        #expect(center.state(of: "windows.leftHalf") == .featureDisabled(Self.leftHalf))
        #expect(center.state(of: "launcher.toggle") == .active(Self.barCombo))
        #expect(Array(registrar.registered.values) == [Self.barCombo])
        #expect(changes.count == 1)
        settings.set(.featureEnabled(.windows), true)
        #expect(center.state(of: "windows.leftHalf") == .active(Self.leftHalf))
        token.cancel()
    }

    @Test func exclusionListSuspendsAll() {
        settings.set(.hotkeyExcludedBundleIDs, ["org.gnu.Emacs"])
        let center = makeCenter()
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        center.frontmostApplicationChanged(bundleID: "org.gnu.Emacs")
        #expect(center.state(of: "windows.leftHalf") == .suspended(Self.leftHalf))
        #expect(registrar.registered.isEmpty)
        center.frontmostApplicationChanged(bundleID: "com.apple.Safari")
        #expect(center.state(of: "windows.leftHalf") == .active(Self.leftHalf))
    }

    @Test func pressingRunsHandlerOnlyWhenActive() {
        let center = makeCenter()
        var fired = 0
        declare(center, "windows.leftHalf", .windows, Self.leftHalf) { fired += 1 }
        registrar.press(Self.leftHalf)
        #expect(fired == 1)
        settings.set(.featureEnabled(.windows), false)
        registrar.press(Self.leftHalf)
        #expect(fired == 1)
    }

    @Test func allListsInDeclarationOrderAndConflictsSummarises() {
        registrar.refused[Self.leftHalf] = -9878
        let center = makeCenter()
        declare(center, "launcher.toggle", .launcher, Self.barCombo)
        declare(center, "windows.leftHalf", .windows, Self.leftHalf)
        declare(center, "windows.none", .windows, nil)
        #expect(center.all.map(\.descriptor.id) == ["launcher.toggle", "windows.leftHalf", "windows.none"])
        #expect(center.all.last?.state == .unbound)
        #expect(center.conflicts.map(\.id) == ["windows.leftHalf"])
    }

    @Test func anotherFeatureCannotTakeOverAHotkeyID() {
        let center = makeCenter()
        var first = 0, second = 0
        declare(center, "launcher.toggle", .launcher, Self.barCombo) { first += 1 }
        declare(center, "launcher.toggle", .clipboard, Self.leftHalf) { second += 1 }
        registrar.press(Self.barCombo)
        registrar.press(Self.leftHalf)
        #expect(first == 1)
        #expect(second == 0)
        #expect(center.all.count == 1)
        #expect(center.all.first?.descriptor.feature == .launcher)
    }
}
