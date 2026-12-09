import AppKit

public extension SettingKey where Value == [String: KeyCombo?] {
    /// `hotkeys.bindings`: user overrides by hotkey ID. A key with `null` means "unbound";
    /// a missing key means "use the default".
    static var hotkeyBindings: SettingKey<[String: KeyCombo?]> {
        SettingKey<[String: KeyCombo?]>("hotkeys.bindings", default: [:])
    }
}

public extension SettingKey where Value == [String] {
    /// `hotkeys.excludedBundleIDs`: while one of these apps is frontmost, every hotkey is unregistered.
    static var hotkeyExcludedBundleIDs: SettingKey<[String]> {
        SettingKey<[String]>("hotkeys.excludedBundleIDs", default: [])
    }
}

public extension SettingKey where Value == [String: [String]] {
    /// `hotkeys.passthrough` (v2 spec 2.4): hotkey ID -> bundle IDs in which that one hotkey is
    /// released to the app. While such an app is frontmost the hotkey is `.suspended(combo)`.
    static var hotkeyPassthrough: SettingKey<[String: [String]]> {
        SettingKey<[String: [String]]>("hotkeys.passthrough", default: ["clipboard.history": ["com.microsoft.Excel"]])
    }
}

/// Registers qalm' global hotkeys with Carbon and runs the clash check of section 4.3.
///
/// Feature enablement comes from the `feature.<id>.enabled` settings, which the centre
/// observes: disabling a feature unregisters its hotkeys at once. Bindings are re-validated at
/// declaration, after wake, when the exclusion list or a feature switch changes, and whenever the
/// shell calls `revalidateAll()` (do so when Settings opens, and from `InputSourceWatcher`).
///
/// v2 (spec 2.4, 2.8): combos are claimed in two passes, first every hotkey with a user override
/// (in declaration order), then every hotkey on its default, so a new default never takes a key
/// the user chose. A hotkey listed in `hotkeys.passthrough` for the frontmost app is suspended
/// while that app is frontmost; the others stay active.
@MainActor public final class HotkeyCenter: HotkeyRegistering {
    private struct Entry {
        var descriptor: HotkeyDescriptor
        var handler: @MainActor () -> Void
        let carbonID: UInt32
        var state: HotkeyState = .unbound
        /// The combo currently registered with the system, if any.
        var registered: KeyCombo?
    }

    private let settings: any SettingsStoring
    private let systemShortcuts: any SystemShortcutProviding
    private let registrar: any HotkeyRegistrar
    private let log: Log
    private var entries: [HotkeyID: Entry] = [:]
    private var order: [HotkeyID] = []
    private var idByCarbonID: [UInt32: HotkeyID] = [:]
    private var nextCarbonID: UInt32 = 1
    private static let probeCarbonID: UInt32 = .max
    private let stateObservers = ObserverList<(HotkeyID, HotkeyState) -> Void>()
    private var settingTokens: [ObservationToken] = []
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var frontmostBundleID: String?
    /// `hotkeys.passthrough` inverted: bundle ID -> hotkey IDs released in that app.
    private var passthroughByBundle: [String: Set<String>] = [:]
    /// A shortcut recorder is listening (`suspendAll()`): nothing is registered with the system,
    /// so the key press reaches the recorder instead of firing a qalm action. States are kept.
    public private(set) var isSuspendedForRecording = false

    /// Production centre: Carbon registration and the live `CopySymbolicHotKeys` table.
    public convenience init(settings: any SettingsStoring, log: Log = Log()) {
        self.init(settings: settings, systemShortcuts: LiveSystemShortcuts(),
                  registrar: CarbonHotkeyRegistrar(), log: log, observeWorkspace: true)
    }

    /// Injectable initializer (tests use a fake registrar and a fixed system table).
    public init(settings: any SettingsStoring,
                systemShortcuts: any SystemShortcutProviding,
                registrar: any HotkeyRegistrar,
                log: Log = Log(),
                observeWorkspace: Bool) {
        self.settings = settings
        self.systemShortcuts = systemShortcuts
        self.registrar = registrar
        self.log = log
        registrar.onPressed = { [weak self] carbonID in self?.fire(carbonID) }

        for feature in FeatureID.allCases {
            settingTokens.append(settings.observe(.featureEnabled(feature)) { [weak self] _ in
                self?.revalidateAll()
            })
        }
        settingTokens.append(settings.observe(.hotkeyExcludedBundleIDs) { [weak self] _ in
            self?.revalidateAll()
        })
        // Any change to the overrides, including "Reset All Settings" and a preset, takes effect
        // at once: old custom keys are released and the defaults registered.
        settingTokens.append(settings.observe(.hotkeyBindings) { [weak self] _ in
            self?.revalidateAll()
        })
        rebuildPassthrough()
        settingTokens.append(settings.observe(.hotkeyPassthrough) { [weak self] _ in
            self?.rebuildPassthrough()
            self?.revalidateAll()
        })
        if observeWorkspace { startWorkspaceObservers() }
    }

    // MARK: HotkeyRegistering

    public func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        if var existing = entries[descriptor.id] {
            // Hotkey IDs are global. A second feature reusing another feature's ID would
            // silently take over its handler, so the first declaration wins and this is logged.
            guard existing.descriptor.feature == descriptor.feature else {
                log.error("Hotkey ID \(public: descriptor.id.rawValue) is already declared by \(public: existing.descriptor.feature.rawValue); ignoring the declaration from \(public: descriptor.feature.rawValue)", category: "hotkeys")
                return
            }
            existing.descriptor = descriptor
            existing.handler = handler
            entries[descriptor.id] = existing
        } else {
            let carbonID = nextCarbonID
            nextCarbonID += 1
            entries[descriptor.id] = Entry(descriptor: descriptor, handler: handler, carbonID: carbonID)
            order.append(descriptor.id)
            idByCarbonID[carbonID] = descriptor.id
        }
        revalidateAll()
    }

    public func state(of id: HotkeyID) -> HotkeyState {
        entries[id]?.state ?? .unbound
    }

    public var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] {
        order.compactMap { id in entries[id].map { ($0.descriptor, $0.state) } }
    }

    public func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? {
        if let conflict = staticConflict(combo, for: id, system: systemShortcuts.symbolicHotKeys()) {
            return conflict
        }
        // Step 4, dry run: try the registration unless this hotkey already holds the combo.
        if entries[id]?.registered == combo { return nil }
        let status = registrar.register(combo, id: Self.probeCarbonID)
        registrar.unregister(id: Self.probeCarbonID)
        return status == 0 ? nil : .registrationFailed(osStatus: status)
    }

    @discardableResult
    public func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState {
        guard let entry = entries[id] else { return .unbound }
        if let combo {
            if let conflict = validate(combo, for: id) {
                log.info("Refused \(combo.displayString) for \(public: id.rawValue): \(public: conflict.logDescription)", category: "hotkeys")
                return .conflict(combo, conflict)
            }
        }
        storeOverride(id, combo, default: entry.descriptor.defaultCombo)
        revalidateAll()
        return state(of: id)
    }

    public func resetToDefault(_ id: HotkeyID) -> HotkeyState {
        var bindings = settings.get(.hotkeyBindings)
        if bindings.removeValue(forKey: id.rawValue) != nil {
            settings.set(.hotkeyBindings, bindings)
        }
        revalidateAll()
        return state(of: id)
    }

    public func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        stateObservers.add(onChange)
    }

    // MARK: Extras for the app shell

    /// Every hotkey currently in conflict, in declaration order.
    public var conflicts: [(id: HotkeyID, combo: KeyCombo, conflict: HotkeyConflict)] {
        order.compactMap { id in
            if case .conflict(let combo, let conflict)? = entries[id]?.state { return (id, combo, conflict) }
            return nil
        }
    }

    /// Number of hotkeys registered with the system right now (Diagnostics).
    public var registeredCount: Int { entries.values.filter { $0.registered != nil }.count }

    /// The combo in effect for `id` (override or default), whatever its state.
    public func binding(for id: HotkeyID) -> KeyCombo? {
        guard let entry = entries[id] else { return nil }
        return binding(for: entry)
    }

    /// Re-runs the clash check for every hotkey and (un)registers to match.
    public func revalidateAll() {
        let system = systemShortcuts.symbolicHotKeys()
        let suspended = isSuspendedByFrontmostApp
        var claimed: [KeyCombo: HotkeyID] = [:]
        var desired: [HotkeyID: HotkeyState] = [:]
        let released = passthroughByBundle[frontmostBundleID ?? ""] ?? []

        // Pass 1: decide each state from steps 1-3. Claims go to user overrides first (in
        // declaration order), then to defaults (v2 spec 2.8 step 3).
        let overrides = settings.get(.hotkeyBindings)
        let claimOrder = order.filter { overrides[$0.rawValue] != nil } + order.filter { overrides[$0.rawValue] == nil }
        for id in claimOrder {
            guard let entry = entries[id] else { continue }
            guard let combo = binding(for: entry) else { desired[id] = .unbound; continue }
            let earlier = claimed[combo]
            if earlier == nil { claimed[combo] = id }
            if !settings.get(.featureEnabled(entry.descriptor.feature)) {
                desired[id] = .featureDisabled(combo)
            } else if let reason = SystemShortcutTable.reservedName(for: combo) {
                desired[id] = .conflict(combo, .reservedBySystem(name: reason))
            } else if SystemShortcutTable.enabledShortcutMatches(combo, in: system) {
                desired[id] = .conflict(combo, .systemShortcutEnabled(name: SystemShortcutTable.systemName(for: combo)))
            } else if let earlier {
                desired[id] = .conflict(combo, .duplicateInQalm(earlier))
            } else if suspended || released.contains(id.rawValue) {
                desired[id] = .suspended(combo)
            } else {
                desired[id] = .active(combo)
            }
        }

        // Pass 2: unregister everything that should no longer hold its registration.
        for id in order {
            guard var entry = entries[id], let registered = entry.registered else { continue }
            if desired[id] != .active(registered) || isSuspendedForRecording {
                registrar.unregister(id: entry.carbonID)
                entry.registered = nil
                entries[id] = entry
            }
        }

        // Pass 3: register (step 4) and publish states.
        for id in order {
            guard var entry = entries[id], var newState = desired[id] else { continue }
            // While a recorder listens, registration waits for `resumeAll()`.
            if case .active(let combo) = newState, entry.registered != combo, !isSuspendedForRecording {
                let status = registrar.register(combo, id: entry.carbonID)
                if status == 0 {
                    entry.registered = combo
                } else {
                    newState = .conflict(combo, .registrationFailed(osStatus: status))
                }
            }
            // Registration was skipped, so a combo another app holds keeps its warning until
            // `resumeAll()` tries it again.
            if isSuspendedForRecording, case .active(let combo) = newState,
               case .conflict(let held, .registrationFailed(_)) = entry.state, held == combo {
                newState = entry.state
            }
            let changed = entry.state != newState
            entry.state = newState
            entries[id] = entry
            if changed {
                if case .conflict(let combo, let conflict) = newState {
                    log.error("Hotkey \(public: id.rawValue) \(combo.displayString): \(public: conflict.logDescription)", category: "hotkeys")
                }
                stateObservers.all.forEach { $0(id, newState) }
            }
        }
    }

    /// Releases every hotkey while a shortcut recorder listens, so it can capture a combo qalm
    /// already uses. Each hotkey keeps its state; `resumeAll()` registers them again. Calling it
    /// twice is the same as once.
    public func suspendAll() {
        guard !isSuspendedForRecording else { return }
        isSuspendedForRecording = true
        revalidateAll()
    }

    /// Ends `suspendAll()`: every active hotkey is registered with the system again.
    public func resumeAll() {
        guard isSuspendedForRecording else { return }
        isSuspendedForRecording = false
        revalidateAll()
    }

    /// Unregisters every hotkey (Quit). Carbon hotkeys also die with the process.
    public func releaseAll() {
        for id in order {
            guard var entry = entries[id], entry.registered != nil else { continue }
            registrar.unregister(id: entry.carbonID)
            entry.registered = nil
            entries[id] = entry
        }
    }

    /// Updates the frontmost app used for the exclusion list. Called from the workspace
    /// notification; exposed for tests.
    public func frontmostApplicationChanged(bundleID: String?) {
        let wasSuspended = isSuspendedByFrontmostApp
        let wasReleased = passthroughByBundle[frontmostBundleID ?? ""] ?? []
        frontmostBundleID = bundleID
        let released = passthroughByBundle[bundleID ?? ""] ?? []
        if wasSuspended != isSuspendedByFrontmostApp || wasReleased != released { revalidateAll() }
    }

    /// Every declared hotkey's descriptor, in declaration order (cheat sheet, presets).
    public var descriptors: [HotkeyDescriptor] { order.compactMap { entries[$0]?.descriptor } }

    /// Replaces every override with the preset's (Settings > Shortcuts > Preset, and the v2
    /// notice's "Keep my v1 shortcuts"). The caller asks for confirmation first.
    /// The v1 layout keeps the custom keys a v1 user had (`hotkeys.bindings.v1`).
    public func applyPreset(_ preset: HotkeyPreset) {
        settings.set(.hotkeyBindings, preset.overrides(declared: descriptors,
                                                       v1Backup: settings.get(.hotkeyBindingsV1Backup)))
        revalidateAll()
    }

    // MARK: Internals

    private func rebuildPassthrough() {
        var map: [String: Set<String>] = [:]
        for (hotkey, bundles) in settings.get(.hotkeyPassthrough) {
            for bundle in bundles { map[bundle, default: []].insert(hotkey) }
        }
        passthroughByBundle = map
    }

    private var isSuspendedByFrontmostApp: Bool {
        guard let frontmostBundleID else { return false }
        return settings.get(.hotkeyExcludedBundleIDs).contains(frontmostBundleID)
    }

    private func binding(for entry: Entry) -> KeyCombo? {
        let bindings = settings.get(.hotkeyBindings)
        if let override = bindings[entry.descriptor.id.rawValue] { return override }
        return entry.descriptor.defaultCombo
    }

    /// Steps 1-3 of the clash check.
    private func staticConflict(_ combo: KeyCombo, for id: HotkeyID, system: [SystemShortcut]) -> HotkeyConflict? {
        if let reason = SystemShortcutTable.reservedName(for: combo) {
            return .reservedBySystem(name: reason)
        }
        if SystemShortcutTable.enabledShortcutMatches(combo, in: system) {
            return .systemShortcutEnabled(name: SystemShortcutTable.systemName(for: combo))
        }
        for other in order where other != id {
            if let entry = entries[other], binding(for: entry) == combo { return .duplicateInQalm(other) }
        }
        return nil
    }

    private func storeOverride(_ id: HotkeyID, _ combo: KeyCombo?, default defaultCombo: KeyCombo?) {
        var bindings = settings.get(.hotkeyBindings)
        if combo == defaultCombo {
            bindings.removeValue(forKey: id.rawValue)
        } else {
            bindings[id.rawValue] = .some(combo)
        }
        settings.set(.hotkeyBindings, bindings)
    }

    private func fire(_ carbonID: UInt32) {
        guard let id = idByCarbonID[carbonID], let entry = entries[id],
              case .active = entry.state else { return }
        entry.handler()
    }

    private func startWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.frontmostApplicationChanged(bundleID: bundleID) }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.revalidateAll() }
        })
    }
}
