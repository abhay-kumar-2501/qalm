import AppKit
import QalmCore
import SwiftUI

/// Keyboard window snapping, the per-window switcher, the snap picker and window layouts (spec
/// 5.3, 2.6, 10.19; design spec 4).
///
/// Coexistence: qalm acts on a window only when one of these hotkeys fires, a command runs or a
/// key is pressed in a qalm panel the user opened. It installs no window observers, no
/// drag-to-snap, no event tap and no global event monitor, and never touches ⌘Tab or macOS's own
/// tiling. Native full-screen windows are refused with a beep. The snap ghost is decoration in
/// qalm's own mouse-transparent panel and leaves in under 0.65 s.
@MainActor public final class WindowsFeature: FeatureModule {
    public static let id: FeatureID = .windows

    static let switcherID: HotkeyID = "windows.switcher"
    static let switcherBackID: HotkeyID = "windows.switcherBack"
    static let restoreID: HotkeyID = "windows.restore"
    static let pickerID: HotkeyID = "windows.picker"
    static let snappedActivityID = "windows.snapped"
    static let layoutActivityID = "windows.layout"
    /// How long the snap activity stays in the Island (spec 2.6).
    static let activitySeconds: Double = 2

    private let context: AppContext
    private let windows: any WindowProviding
    private let screens: any ScreenProviding
    private let snapper: WindowSnapper
    private let switcher: WindowSwitcher
    private let presenter: any SwitcherPresenting
    let layoutStore: WindowLayoutStore
    private let layoutApplier: WindowLayoutApplier
    private let namePrompter: any LayoutNamePrompting
    private let ghost: any SnapGhostPresenting
    private let pickerPresenter: any SnapPickerPresenting
    private let pickerWindows: any PickerWindowSourcing
    private let miniScreens: MiniScreenFactory
    private let miniSources: any MiniScreenSourcing
    private let appLookup: @MainActor (String) -> (path: String?, running: Bool)
    private let beep: @MainActor () -> Void
    private var provider: WindowCommandsProvider?
    private var running = false
    private var accessibilityPrompted = false
    private var accessibilityNoticed = false
    /// The arrangement captured by "Save window layout…", held until it is named in the bar.
    private(set) var pendingLayout: WindowLayout?
    /// The open picker's controller.
    private(set) var picker: SnapPickerController?

    public convenience init(context: AppContext) {
        let enumerator = LiveWindowEnumerator()
        let screens = LiveScreenProvider()
        let settings = context.settings
        self.init(context: context,
                  windows: LiveWindowProvider(),
                  screens: screens,
                  enumerator: enumerator,
                  layoutEnumerator: enumerator,
                  presenter: SwitcherPanelPresenter(hud: context.hud, thumbnailsAllowed: {
                      settings.get(.windowsThumbnails)
                  }),
                  modifiers: LiveModifierState(),
                  layoutStore: WindowLayoutStore(directory: context.settingsDirectory),
                  namePrompter: AlertLayoutNamePrompter(),
                  ghost: SnapGhost(screens: screens, showsSizeLabel: {
                      // The Island already shows `windows.snapped`; never show the size twice.
                      !settings.get(.featureEnabled(.island))
                  }),
                  pickerPresenter: SnapPickerPresenter(),
                  pickerWindows: LivePickerWindows(),
                  miniSources: LiveMiniScreenSources(screens: screens),
                  appLookup: { bundleID in
                      (NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path,
                       !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty)
                  },
                  beep: { NSSound.beep() })
    }

    init(context: AppContext, windows: any WindowProviding, screens: any ScreenProviding,
         enumerator: any WindowEnumerating, layoutEnumerator: any LayoutWindowEnumerating = NoLayoutWindows(),
         presenter: any SwitcherPresenting, modifiers: any ModifierStateProviding,
         layoutStore: WindowLayoutStore, namePrompter: any LayoutNamePrompting = AlertLayoutNamePrompter(),
         ghost: (any SnapGhostPresenting)? = nil,
         pickerPresenter: (any SnapPickerPresenting)? = nil,
         pickerWindows: (any PickerWindowSourcing)? = nil,
         miniSources: (any MiniScreenSourcing)? = nil,
         appLookup: @escaping @MainActor (String) -> (path: String?, running: Bool) = { _ in (nil, true) },
         beep: @escaping @MainActor () -> Void) {
        self.context = context
        self.windows = windows
        self.screens = screens
        self.snapper = WindowSnapper(windows: windows, screens: screens)
        self.switcher = WindowSwitcher(enumerator: enumerator, presenter: presenter, modifiers: modifiers)
        self.presenter = presenter
        self.layoutStore = layoutStore
        self.layoutApplier = WindowLayoutApplier(enumerator: layoutEnumerator, screens: screens)
        self.namePrompter = namePrompter
        self.ghost = ghost ?? NoSnapGhost()
        self.pickerPresenter = pickerPresenter ?? NoSnapPicker()
        self.pickerWindows = pickerWindows ?? FocusedWindowOnly(windows: windows)
        let sources = miniSources ?? ScreensOnlySources(screens: screens)
        self.miniSources = sources
        self.miniScreens = MiniScreenFactory(sources: sources, windows: windows)
        self.appLookup = appLookup
        self.beep = beep

        let tab = KeyCode.tab
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.switcherID, title: "Window switcher", feature: .windows,
                             defaultCombo: KeyCombo(keyCode: tab, modifiers: [.control, .option]))
        ) { [weak self] in self?.switcherPressed(forward: true) }
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.switcherBackID, title: "Window switcher (backward)", feature: .windows,
                             defaultCombo: KeyCombo(keyCode: tab, modifiers: [.control, .option, .shift]))
        ) { [weak self] in self?.switcherPressed(forward: false) }
        for action in SnapAction.allCases {
            context.hotkeys.declare(
                HotkeyDescriptor(id: action.hotkeyID, title: action.shortcutTitle, feature: .windows,
                                 defaultCombo: action.defaultCombo)
            ) { [weak self] in self?.snapHotkey(action) }
        }
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.restoreID, title: "Restore window", feature: .windows, defaultCombo: nil)
        ) { [weak self] in
            guard let self else { return }
            if self.switcher.isOpen {
                self.forwardToSwitcher(Self.restoreID, fallback: nil)
            } else {
                self.run(.restore)
            }
        }
        // Ships unbound (design spec 0: thirteen default keys); a command-bar command too.
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.pickerID, title: "Arrange window", feature: .windows, defaultCombo: nil)
        ) { [weak self] in self?.openPicker(targetPID: nil) }

        configureSwitcher()
        provider = WindowCommandsProvider(hotkeys: context.hotkeys, store: layoutStore, performer: self)
    }

    public func start() {
        running = true
        registerVerbs()
    }

    public func stop() {
        running = false
        context.verbs.unregisterAll(for: .windows)
        switcher.cancel()
        presenter.hide()
        closePicker()
        ghost.hide()
        pendingLayout = nil
        refusalDismissal?.cancel()
        snapper.reset()
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(WindowsSettingsView(store: layoutStore, settings: context.settings, permissions: context.permissions,
                                    hotkeys: context.hotkeys,
                                    preview: { [weak self] layout in self?.layoutPreview(layout).first }))
    }

    public func menuItems() -> [NSMenuItem] {
        guard running else { return [] }
        let arrange = WindowsMenuAction { [weak self] in self?.openPicker(targetPID: nil) }
        let restore = WindowsMenuAction { [weak self] in self?.run(.restore) }
        menuTargets = [arrange, restore]
        let rows: [(WindowsMenuAction, String, String, HotkeyID)] = [
            (arrange, "Arrange Window", "rectangle.3.group", Self.pickerID),
            (restore, "Restore Window", "arrow.uturn.backward.square", Self.restoreID),
        ]
        return rows.map { action, title, symbol, hotkey in
            let item = NSMenuItem(title: title, action: #selector(WindowsMenuAction.run), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            MenuShortcut.decorate(item, hotkey: hotkey, registry: context.hotkeys)
            return item
        }
    }
    private var menuTargets: [WindowsMenuAction] = []

    private func configureSwitcher() {
        let settings = context.settings
        let permissions = context.permissions
        switcher.gridAvailable = {
            WindowsSettings.gridAvailable(screenRecording: permissions.status(.screenRecording),
                                          thumbnails: settings.get(.windowsThumbnails))
        }
        switcher.loadStyle = { settings.get(.windowsSwitcherStyle) }
        switcher.saveStyle = { settings.set(.windowsSwitcherStyle, $0) }
        switcher.maximize = { [weak self] pid in self?.run(.snap(.maximize), pid: pid) }
        switcher.refused = { [weak self] in self?.beep() }
    }

    // MARK: - Actions

    @discardableResult
    func snap(_ action: SnapAction) -> SnapOutcome? { run(.snap(action)) }

    /// A snap hotkey fired. While the window switcher is open the snap keys are suspended: they
    /// share ⌃⌥ with the switcher, and snapping a window behind the open list is never meant.
    /// The key still belongs to the switcher, so what was actually pressed is handed on (by the
    /// combo's key, so a rebound key behaves too): arrows move, Return switches, a letter types.
    func snapHotkey(_ action: SnapAction) {
        guard switcher.isOpen else {
            snap(action)
            return
        }
        forwardToSwitcher(action.hotkeyID, fallback: action.defaultCombo)
    }

    private func forwardToSwitcher(_ id: HotkeyID, fallback: KeyCombo?) {
        let combo = context.hotkeys.state(of: id).combo ?? fallback
        guard let combo, let key = SwitcherKey.forHotkey(combo) else { return }
        _ = switcher.handle(key)
    }

    /// A hotkey or a command: needs Accessibility, beeps and logs on a refusal, posts the activity.
    @discardableResult
    func run(_ command: WindowCommand, pid: pid_t? = nil) -> SnapOutcome? {
        guard running, ensureAccessibility() else { return nil }
        let outcome = execute(command, pid: pid)
        if case .refused(let reason) = outcome {
            beep()
            showRefusal(reason)
            context.log.info("window \(command.title) refused: \(reason)", category: "windows")
        }
        return outcome
    }

    /// The snap itself, its activity and its ghost; no permission prompt, no beep.
    private func execute(_ command: WindowCommand, pid: pid_t?) -> SnapOutcome {
        let outcome = snapper.perform(command, pid: pid)
        if case .placed(let frame, let from) = outcome {
            postSnapped(command, frame: frame)
            showGhost(from: from, to: frame)
        }
        return outcome
    }

    /// The ghost is created after the AX calls returned, so the snap itself is not slowed.
    private func showGhost(from: CGRect?, to: CGRect) {
        guard context.settings.get(.windowsSnapGhost) else { return }
        ghost.show(from: from, to: to, delay: 0)
    }

    private func postSnapped(_ command: WindowCommand, frame: CGRect) {
        let width = Int(frame.width.rounded()), height = Int(frame.height.rounded())
        let size = "\(width)x\(height)"
        // The readout holds eight characters; a bigger size is still in the subtitle.
        let readout: ActivityReadout = size.count <= Activity.maxReadoutCharacters ? .text(size) : .none
        context.activities.post(Activity(
            id: Self.snappedActivityID, kind: .windowSnap, lifetime: .transient(seconds: Self.activitySeconds),
            glyph: ActivityGlyph(symbol: "rectangle.split.2x1", tint: .accent), readout: readout,
            title: command.title, subtitle: "\(width) x \(height) pt"))
    }

    static let refusalNoticeID = "windows.refused"
    static let accessibilityNoticeID = "windows.needsAccessibility"

    /// Says why a window could not be placed, in a plain sentence (replaces an earlier one).
    private func showRefusal(_ reason: SnapRefusal) {
        let notices = context.notices
        notices.show(Notice(id: Self.refusalNoticeID, title: "Window not moved", message: reason.message,
                            symbol: "macwindow"))
        // A refusal is a passing remark: it leaves by itself and never lingers on screen.
        refusalDismissal?.cancel()
        let sleep = noticeSleep
        refusalDismissal = Task { @MainActor in
            try? await sleep(Self.refusalNoticeDuration)
            guard !Task.isCancelled else { return }
            notices.dismiss(id: Self.refusalNoticeID)
        }
    }

    static let refusalNoticeDuration: Duration = .seconds(4)
    /// How long a refusal notice stays; tests pass one that returns at once.
    var noticeSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private var refusalDismissal: Task<Void, Never>?

    func switcherPressed(forward: Bool) {
        guard running, ensureAccessibility() else { return }
        if !switcher.hotkeyPressed(forward: forward) { beep() }
    }

    /// Without Accessibility the keys do nothing but, once per launch, open onboarding's
    /// Accessibility step (which explains what needs it, has the Grant button and a live status
    /// dot); later presses just beep.
    private func ensureAccessibility() -> Bool {
        if accessibilityGranted { return true }
        guard !accessibilityPrompted else {
            // The first press opened onboarding. The second says it in a notice with a button
            // (once, never together with onboarding); later ones only beep, so a held key never
            // buries the screen.
            if !accessibilityNoticed {
                accessibilityNoticed = true
                let permissions = context.permissions
                context.notices.show(Notice(
                    id: Self.accessibilityNoticeID, title: "Windows needs Accessibility",
                    message: "qalm needs Accessibility to move windows.",
                    symbol: "hand.raised",
                    actions: [Notice.Action(id: "open", title: "Open Settings", role: .primary) {
                        permissions.openSystemSettings(for: .accessibility)
                    }]))
            } else {
                beep()
            }
            return false
        }
        accessibilityPrompted = true
        context.navigator.openOnboarding(at: .accessibility)
        return false
    }

    private var accessibilityGranted: Bool { context.permissions.status(.accessibility) == .granted }

    // MARK: - Snap picker

    /// Opens the picker on the focused window of `targetPID` (nil: the frontmost app). A second
    /// press closes it. Without Accessibility only the usual single prompt happens.
    func openPicker(targetPID: pid_t?) {
        guard running, ensureAccessibility() else { return }
        if picker != nil, pickerPresenter.isVisible {
            closePicker()
            return
        }
        let store = layoutStore
        let applier = layoutApplier
        let factory = miniScreens
        let actions = SnapPickerActions(
            perform: { [weak self] command, pid in self?.run(command, pid: pid) },
            revert: { [weak self] window, frame in self?.revertWindow(window, to: frame) },
            layoutNames: { store.layouts.map(\.name) },
            applyLayout: { [weak self] name in self?.applyLayoutFromPicker(name) ?? [] },
            captureLayout: { applier.capture(name: "") },
            saveLayout: { store.save($0) },
            suggestedLayoutName: { store.suggestedName() },
            layoutPreview: { [weak self] name in
                guard let self, let layout = store.layout(named: name) else { return nil }
                return self.layoutPreview(layout).first
            },
            beep: beep)
        let controller = SnapPickerController(
            pid: targetPID, source: pickerWindows, actions: actions,
            screens: { [screens] in screens.screens },
            specBuilder: { target, ghost in factory.spec(target: target, ghost: ghost) },
            displayNames: factory.details.enumerated().map { $0.element.name ?? "Display \($0.offset + 1)" },
            close: { [weak self] in self?.closePicker() })
        guard controller.target != nil else {
            beep()
            return
        }
        picker = controller
        pickerPresenter.show(controller, near: controller.target?.frame())
    }

    private func closePicker() {
        picker = nil
        pickerPresenter.hide()
    }

    /// The picker's Esc: the window goes back, with a ghost.
    private func revertWindow(_ window: any SnappableWindow, to frame: CGRect) {
        let outcome = snapper.revert(window, to: frame)
        if case .placed(let placed, let from) = outcome { showGhost(from: from, to: placed) }
    }

    // MARK: - Layouts

    /// Applies a saved layout. Returns nil when it does not exist.
    @discardableResult
    func applyLayoutNow(named name: String) -> LayoutApplyResult? {
        applyLayoutRecording(named: name)?.result
    }

    /// The picker's number keys: the layout is applied and every moved window is returned so Esc
    /// can put all of them back.
    private func applyLayoutFromPicker(_ name: String) -> [(window: any SnappableWindow, from: CGRect)] {
        guard running, let applied = applyLayoutRecording(named: name) else { return [] }
        if applied.result.moved == 0 { beep() }
        return applied.windows
    }

    private func applyLayoutRecording(named name: String)
        -> (result: LayoutApplyResult, windows: [(window: any SnappableWindow, from: CGRect)])? {
        guard let layout = layoutStore.layout(named: name) else { return nil }
        let (result, moves, windows) = layoutApplier.applyRecordingMoves(layout)
        context.activities.post(Activity(
            id: Self.layoutActivityID, kind: .windowSnap, lifetime: .transient(seconds: Self.activitySeconds),
            glyph: ActivityGlyph(symbol: "rectangle.3.group", tint: .accent),
            readout: .text("\(result.moved) win"), title: "Layout: \(layout.name)",
            subtitle: result.skipped == 0 ? nil : "\(result.skipped) skipped"))
        if context.settings.get(.windowsSnapGhost), !moves.isEmpty {
            ghost.showMany(moves)
        }
        return (result, windows)
    }

    /// Mini screens of a layout, apps not running dimmed.
    func layoutPreview(_ layout: WindowLayout) -> [MiniScreenSpec] {
        let lookup = appLookup
        return MiniScreenBuilder.layoutSpecs(layout, screens: screens.screens,
                                             iconPath: { lookup($0).path }, isRunning: { lookup($0).running })
    }

    // MARK: - Verbs

    private func registerVerbs() {
        context.verbs.register(Verb(
            id: "windows.applyLayout", title: "Apply Window Layout", feature: .windows,
            parameters: [VerbParameter(name: "name", title: "Layout name", kind: .text)],
            effect: .benign,
            describe: { [layoutStore] params in
                let name = params["name"]?.text ?? ""
                guard let layout = layoutStore.layout(named: name) else {
                    return "Apply the window layout \(name) (none saved with that name)"
                }
                return "Move and size the open windows to the layout \(layout.name)"
            },
            run: { [weak self] params, _ in
                guard let self else { return .failed("Windows is off") }
                return self.applyLayoutVerb(name: params["name"]?.text ?? "")
            }))
        let choices = SnapAction.allCases.map(\.rawValue) + ["restore"]
        context.verbs.register(Verb(
            id: "windows.snap", title: "Snap Window", feature: .windows,
            parameters: [VerbParameter(name: "action", title: "Placement", kind: .choice(choices))],
            effect: .benign,
            describe: { params in
                let choice = params["action"]?.choice ?? ""
                let title = SnapAction(rawValue: choice)?.title ?? (choice == "restore" ? "Restore" : choice)
                return "Place the focused window: \(title)"
            },
            run: { [weak self] params, _ in
                guard let self else { return .failed("Windows is off") }
                return self.snapVerb(choice: params["action"]?.choice ?? "")
            }))
    }

    func applyLayoutVerb(name: String) -> VerbOutcome {
        guard running else { return .failed("Windows is off") }
        guard accessibilityGranted else { return .failed("qalm needs Accessibility to move windows. Allow it in System Settings > Privacy & Security > Accessibility.") }
        guard let result = applyLayoutNow(named: name) else { return .failed("No window layout named \(name)") }
        return .done("Moved \(result.moved) \(result.moved == 1 ? "window" : "windows")"
                     + (result.skipped == 0 ? "" : ", skipped \(result.skipped)"))
    }

    func snapVerb(choice: String) -> VerbOutcome {
        guard running else { return .failed("Windows is off") }
        guard accessibilityGranted else { return .failed("qalm needs Accessibility to move windows. Allow it in System Settings > Privacy & Security > Accessibility.") }
        let command: WindowCommand
        if choice == "restore" {
            command = .restore
        } else if let action = SnapAction(rawValue: choice) {
            command = .snap(action)
        } else {
            return .failed("Unknown placement \(choice)")
        }
        switch execute(command, pid: nil) {
        case .placed(let frame, _):
            return .done("\(command.title): \(Int(frame.width.rounded())) x \(Int(frame.height.rounded())) pt")
        case .refused(let reason):
            return .failed(reason.message)
        }
    }
}

extension WindowsFeature: WindowCommandPerforming {
    func performWindowCommand(_ command: WindowCommand, targetPID: pid_t?) {
        run(command, pid: targetPID)
    }

    func applyLayout(named name: String) {
        guard running, ensureAccessibility() else { return }
        guard let result = applyLayoutNow(named: name), result.moved > 0 else {
            beep()
            return
        }
    }

    /// The verb-less menu path: capture, then the name prompt.
    func saveLayoutInteractively() async {
        guard running, ensureAccessibility() else { return }
        // Capture before the name prompt: that is the arrangement the user means.
        let captured = layoutApplier.capture(name: "")
        guard !captured.windows.isEmpty else {
            beep()
            return
        }
        guard let name = await namePrompter.askName(suggestion: layoutStore.suggestedName()) else { return }
        var layout = captured
        layout.name = name
        if !layoutStore.save(layout) { beep() }
    }

    func captureLayoutForNaming() -> Bool {
        guard running, ensureAccessibility() else { return false }
        let captured = layoutApplier.capture(name: "")
        guard !captured.windows.isEmpty else {
            pendingLayout = nil
            beep()
            return false
        }
        pendingLayout = captured
        return true
    }

    func savePendingLayout(named name: String) -> Bool {
        guard running, ensureAccessibility() else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var layout = pendingLayout ?? layoutApplier.capture(name: "")
        guard !trimmed.isEmpty, !layout.windows.isEmpty else {
            beep()
            return false
        }
        layout.name = trimmed
        guard layoutStore.save(layout) else {
            beep()
            return false
        }
        pendingLayout = nil
        return true
    }

    func previewSnapshot() -> WindowPreviewSnapshot? {
        let screens = miniSources.screens
        guard running, !screens.isEmpty else { return nil }
        let windows = miniSources.onScreenWindows()
        var paths: [pid_t: String] = [:]
        for window in windows where paths[window.pid] == nil {
            if let path = miniSources.bundlePath(for: window.pid) { paths[window.pid] = path }
        }
        let target = accessibilityGranted ? self.windows.focusedWindow(of: nil)?.frame() : nil
        return WindowPreviewSnapshot(screens: screens, details: miniSources.details(), windows: windows,
                                     target: target, bundlePaths: paths)
    }
}

/// Used where no layout enumerator is given: there are no windows to record or move.
@MainActor final class NoLayoutWindows: LayoutWindowEnumerating {
    init() {}
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)] { [] }
}

/// Used where no ghost is given (tests): draws nothing.
@MainActor final class NoSnapGhost: SnapGhostPresenting {
    func show(from: CGRect?, to: CGRect, delay: TimeInterval) {}
    func hide() {}
}

/// Used where no picker presenter is given (tests): shows nothing.
@MainActor final class NoSnapPicker: SnapPickerPresenting {
    func show(_ controller: SnapPickerController, near frame: CGRect?) {}
    func hide() {}
    var isVisible: Bool { false }
}

/// The picker's window source when none is given: the focused window only.
@MainActor final class FocusedWindowOnly: PickerWindowSourcing {
    private let windows: any WindowProviding
    init(windows: any WindowProviding) { self.windows = windows }
    func windows(of pid: pid_t?) -> (windows: [PickerWindow], focusedIndex: Int?) {
        guard let window = windows.focusedWindow(of: pid) else { return ([], nil) }
        return ([PickerWindow(window: window, title: "")], 0)
    }
    func focus(_ window: any SnappableWindow, pid: pid_t?) {}
    func appInfo(pid: pid_t?) -> (name: String, bundlePath: String?) { ("Window", nil) }
}

/// Mini screen sources from the screen frames alone: no wallpaper, no window list.
@MainActor final class ScreensOnlySources: MiniScreenSourcing {
    private let provider: any ScreenProviding
    init(screens: any ScreenProviding) { provider = screens }
    var screens: [ScreenInfo] { provider.screens }
    func details() -> [ScreenDetails] { provider.screens.map { _ in ScreenDetails() } }
    func onScreenWindows() -> [CGWindowEntry] { [] }
    func bundlePath(for pid: pid_t) -> String? { nil }
}

/// Target object for status-menu items (NSMenuItem holds its target weakly).
@MainActor final class WindowsMenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

extension SwitcherKey {
    /// The switcher key for a hotkey that fired while the switcher was open: what the user's
    /// finger pressed, by key code. nil for keys the switcher has no use for.
    static func forHotkey(_ combo: KeyCombo) -> SwitcherKey? {
        switch combo.keyCode {
        case KeyCode.upArrow: return .up
        case KeyCode.downArrow: return .down
        case KeyCode.leftArrow: return .left
        case KeyCode.rightArrow: return .right
        case KeyCode.returnKey, 76: return .commit
        case KeyCode.escape: return .cancel
        case KeyCode.tab: return .tab(backward: combo.modifiers.contains(.shift))
        case KeyCode.delete: return .deleteBackward
        case KeyCode.space: return .text(" ")
        default:
            guard let name = KeyCode.name(for: combo.keyCode), name.count == 1 else { return nil }
            return .text(name.lowercased())
        }
    }
}
