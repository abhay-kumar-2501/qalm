import AppKit
import MACECore
import SwiftUI

/// Keyboard window snapping and the per-window switcher (spec section 5.3).
///
/// Coexistence: MACE acts on a window only when one of these hotkeys fires. It installs no
/// window observers, no drag-to-snap, no event tap and no global event monitor, and never
/// touches ⌘Tab or macOS's own tiling. Native full-screen windows are refused with a beep.
@MainActor public final class WindowsFeature: FeatureModule {
    public static let id: FeatureID = .windows

    static let switcherID: HotkeyID = "windows.switcher"
    static let switcherBackID: HotkeyID = "windows.switcherBack"

    private let context: AppContext
    private let snapper: WindowSnapper
    private let switcher: WindowSwitcher
    private let presenter: any SwitcherPresenting
    private let beep: @MainActor () -> Void
    private var running = false
    private var accessibilityPrompted = false

    public convenience init(context: AppContext) {
        let presenter = SwitcherPanelPresenter()
        self.init(context: context,
                  windows: LiveWindowProvider(),
                  screens: LiveScreenProvider(),
                  enumerator: LiveWindowEnumerator(),
                  presenter: presenter,
                  modifiers: LiveModifierState(),
                  beep: { NSSound.beep() })
    }

    init(context: AppContext, windows: any WindowProviding, screens: any ScreenProviding,
         enumerator: any WindowEnumerating, presenter: any SwitcherPresenting,
         modifiers: any ModifierStateProviding, beep: @escaping @MainActor () -> Void) {
        self.context = context
        self.snapper = WindowSnapper(windows: windows, screens: screens)
        self.switcher = WindowSwitcher(enumerator: enumerator, presenter: presenter, modifiers: modifiers)
        self.presenter = presenter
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
    }

    public func start() {
        running = true
    }

    public func stop() {
        running = false
        switcher.cancel()
        presenter.hide()
        snapper.reset()
    }

    public var commandProviders: [any CommandProvider] { [] }

    public func makeSettingsView() -> AnyView? { nil }

    public func menuItems() -> [NSMenuItem] { [] }

    // MARK: - Actions

    @discardableResult
    func snap(_ action: SnapAction) -> SnapOutcome? {
        guard running, ensureAccessibility() else { return nil }
        let outcome = snapper.perform(action)
        if case .refused(let reason) = outcome {
            beep()
            context.log.info("snap \(action.rawValue) refused: \(reason)", category: "windows")
        }
        return outcome
    }

    func switcherPressed(forward: Bool) {
        guard running, ensureAccessibility() else { return }
        if !switcher.hotkeyPressed(forward: forward) { beep() }
    }

    /// Without Accessibility the keys do nothing but show one prompt per launch that leads to
    /// the Accessibility pane; later presses just beep.
    private func ensureAccessibility() -> Bool {
        if context.permissions.status(.accessibility) == .granted { return true }
        guard !accessibilityPrompted else {
            beep()
            return false
        }
        accessibilityPrompted = true
        let request = ConfirmationRequest(
            title: "MACE needs Accessibility access",
            message: "Window snapping and the window switcher use Accessibility to move and focus "
                + "windows. MACE acts on a window only when you press one of its shortcuts.",
            confirmTitle: "Open Accessibility Settings",
            style: .normal)
        let context = self.context
        Task { @MainActor in
            if await context.confirm.confirm(request) {
                context.permissions.request(.accessibility)
            }
        }
        return false
    }
}
