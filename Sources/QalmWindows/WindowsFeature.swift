import AppKit
import QalmCore
import SwiftUI

/// Keyboard window snapping, the per-window switcher and window layouts (spec 5.3, 2.6, 10.19).
///
/// Coexistence: qalm acts on a window only when one of these hotkeys fires or a command runs. It
/// installs no window observers, no drag-to-snap, no event tap and no global event monitor, and
/// never touches ⌘Tab or macOS's own tiling. Native full-screen windows are refused with a beep.
@MainActor public final class WindowsFeature: FeatureModule {
    public static let id: FeatureID = .windows

    static let switcherID: HotkeyID = "windows.switcher"
    static let switcherBackID: HotkeyID = "windows.switcherBack"
    static let restoreID: HotkeyID = "windows.restore"
    static let snappedActivityID = "windows.snapped"
    static let layoutActivityID = "windows.layout"
    /// How long the snap activity stays in the Island (spec 2.6).
    static let activitySeconds: Double = 2

    private let context: AppContext
    private let snapper: WindowSnapper
    private let switcher: WindowSwitcher
    private let presenter: any SwitcherPresenting
    let layoutStore: WindowLayoutStore
    private let layoutApplier: WindowLayoutApplier
    private let namePrompter: any LayoutNamePrompting
    private let beep: @MainActor () -> Void
    private var provider: WindowCommandsProvider?
    private var running = false
    private var accessibilityPrompted = false

    public convenience init(context: AppContext) {
        let enumerator = LiveWindowEnumerator()
        self.init(context: context,
                  windows: LiveWindowProvider(),
                  screens: LiveScreenProvider(),
                  enumerator: enumerator,
                  layoutEnumerator: enumerator,
                  presenter: SwitcherPanelPresenter(hud: context.hud),
                  modifiers: LiveModifierState(),
                  layoutStore: WindowLayoutStore(directory: context.settingsDirectory),
                  namePrompter: AlertLayoutNamePrompter(),
                  beep: { NSSound.beep() })
    }

    init(context: AppContext, windows: any WindowProviding, screens: any ScreenProviding,
         enumerator: any WindowEnumerating, layoutEnumerator: any LayoutWindowEnumerating = NoLayoutWindows(),
         presenter: any SwitcherPresenting, modifiers: any ModifierStateProviding,
         layoutStore: WindowLayoutStore, namePrompter: any LayoutNamePrompting = AlertLayoutNamePrompter(),
         beep: @escaping @MainActor () -> Void) {
        self.context = context
        self.snapper = WindowSnapper(windows: windows, screens: screens)
        self.switcher = WindowSwitcher(enumerator: enumerator, presenter: presenter, modifiers: modifiers)
        self.presenter = presenter
        self.layoutStore = layoutStore
        self.layoutApplier = WindowLayoutApplier(enumerator: layoutEnumerator, screens: screens)
        self.namePrompter = namePrompter
        self.beep = beep

        let tab = KeyCode.tab
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.switcherID, title: "Window Switcher", feature: .windows,
                             defaultCombo: KeyCombo(keyCode: tab, modifiers: [.control, .option]))
        ) { [weak self] in self?.switcherPressed(forward: true) }
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.switcherBackID, title: "Window Switcher (Backward)", feature: .windows,
                             defaultCombo: KeyCombo(keyCode: tab, modifiers: [.control, .option, .shift]))
        ) { [weak self] in self?.switcherPressed(forward: false) }
        for action in SnapAction.allCases {
            context.hotkeys.declare(
                HotkeyDescriptor(id: action.hotkeyID, title: action.title, feature: .windows,
                                 defaultCombo: action.defaultCombo)
            ) { [weak self] in self?.snap(action) }
        }
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.restoreID, title: "Restore Window", feature: .windows, defaultCombo: nil)
        ) { [weak self] in self?.run(.restore) }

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
        snapper.reset()
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(WindowsSettingsView(store: layoutStore).hudEnvironment(context.hud))
    }

    public func menuItems() -> [NSMenuItem] { [] }

    // MARK: - Actions

    @discardableResult
    func snap(_ action: SnapAction) -> SnapOutcome? { run(.snap(action)) }

    /// A hotkey or a command: needs Accessibility, beeps and logs on a refusal, posts the activity.
    @discardableResult
    func run(_ command: WindowCommand, pid: pid_t? = nil) -> SnapOutcome? {
        guard running, ensureAccessibility() else { return nil }
        let outcome = execute(command, pid: pid)
        if case .refused(let reason) = outcome {
            beep()
            context.log.info("window \(command.title) refused: \(reason)", category: "windows")
        }
        return outcome
    }

    /// The snap itself and its activity; no permission prompt, no beep.
    private func execute(_ command: WindowCommand, pid: pid_t?) -> SnapOutcome {
        let outcome = snapper.perform(command, pid: pid)
        if case .placed(let frame) = outcome { postSnapped(command, frame: frame) }
        return outcome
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
            beep()
            return false
        }
        accessibilityPrompted = true
        context.navigator.openOnboarding(at: .accessibility)
        return false
    }

    private var accessibilityGranted: Bool { context.permissions.status(.accessibility) == .granted }

    // MARK: - Layouts

    /// Applies a saved layout. Returns nil when it does not exist.
    @discardableResult
    func applyLayoutNow(named name: String) -> LayoutApplyResult? {
        guard let layout = layoutStore.layout(named: name) else { return nil }
        let result = layoutApplier.apply(layout)
        context.activities.post(Activity(
            id: Self.layoutActivityID, kind: .windowSnap, lifetime: .transient(seconds: Self.activitySeconds),
            glyph: ActivityGlyph(symbol: "rectangle.3.group", tint: .accent),
            readout: .text("\(result.moved) win"), title: "Layout: \(layout.name)",
            subtitle: result.skipped == 0 ? nil : "\(result.skipped) skipped"))
        return result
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
        guard accessibilityGranted else { return .failed("Accessibility permission is needed to move windows") }
        guard let result = applyLayoutNow(named: name) else { return .failed("No window layout named \(name)") }
        return .done("Moved \(result.moved) \(result.moved == 1 ? "window" : "windows")"
                     + (result.skipped == 0 ? "" : ", skipped \(result.skipped)"))
    }

    func snapVerb(choice: String) -> VerbOutcome {
        guard running else { return .failed("Windows is off") }
        guard accessibilityGranted else { return .failed("Accessibility permission is needed to move windows") }
        let command: WindowCommand
        if choice == "restore" {
            command = .restore
        } else if let action = SnapAction(rawValue: choice) {
            command = .snap(action)
        } else {
            return .failed("Unknown placement \(choice)")
        }
        switch execute(command, pid: nil) {
        case .placed(let frame):
            return .done("\(command.title): \(Int(frame.width.rounded())) x \(Int(frame.height.rounded())) pt")
        case .refused(let reason):
            return .failed("Could not place the window: \(reason)")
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
}

/// Used where no layout enumerator is given: there are no windows to record or move.
@MainActor final class NoLayoutWindows: LayoutWindowEnumerating {
    init() {}
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)] { [] }
}
