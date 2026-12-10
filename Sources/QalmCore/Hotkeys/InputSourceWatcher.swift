import Carbon
import Foundation

public extension SettingKey where Value == Bool {
    /// `hotkeys.inputSourceNoticeShown`: the ⌃⌥Space notice was shown in the current conflict
    /// episode. Cleared when the conflict ends, so the next episode shows it again.
    static var hotkeyInputSourceNoticeShown: SettingKey<Bool> {
        SettingKey<Bool>("hotkeys.inputSourceNoticeShown", default: false)
    }
}

/// Gives ⌃⌥Space back to macOS the moment the user adds a second keyboard input source
/// (spec 2.3), and offers ⌃⌥⌘Space instead. No polling, no key monitoring.
///
/// - Listens for the distributed notifications `kTISNotifyEnabledKeyboardInputSourcesChanged`
///   and `kTISNotifySelectedKeyboardInputSourceChanged`, and on either calls `revalidate`
///   (`HotkeyCenter.revalidateAll()`). The clash check then finds the enabled "Select next source
///   in Input menu" entry and `launcher.toggle` becomes `.conflict(⌃⌥Space, .systemShortcutEnabled)`.
/// - Watches `launcher.toggle`'s state. On entering that conflict it shows one notice per
///   episode ("Use ⌃⌥⌘Space", "Choose another…", "Not now"); it never rebinds without the click.
///   When the conflict clears, the episode ends and the notice is withdrawn.
@MainActor public final class InputSourceWatcher {
    public static let hotkeyID: HotkeyID = "launcher.toggle"
    /// ⌃⌥Space, the v2 default for the command bar and macOS's "Select next source" key.
    public static let inputSourceCombo = KeyCombo(keyCode: KeyCode.space, modifiers: [.control, .option])
    /// ⌃⌥⌘Space, the offered fallback (spec 2.2: reserved for this, never bound by default).
    public static let fallbackCombo = KeyCombo(keyCode: KeyCode.space, modifiers: [.control, .option, .command])
    public static let noticeID = "hotkeys.inputSource"

    public static let enabledSourcesChanged = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
    public static let selectedSourceChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    private let hotkeys: any HotkeyRegistering
    private let settings: any SettingsStoring
    private let notices: any NoticePresenting
    private let navigator: @MainActor () -> any AppNavigating
    private let revalidate: @MainActor () -> Void
    private let center: NotificationCenter
    private var observers: [any NSObjectProtocol] = []
    private var stateToken: ObservationToken?

    /// - Parameters:
    ///   - navigator: read at click time, so the shell's navigator is used once installed.
    ///   - revalidate: `HotkeyCenter.revalidateAll`.
    ///   - center: `DistributedNotificationCenter.default()` in the app; a plain centre in tests.
    public init(hotkeys: any HotkeyRegistering, settings: any SettingsStoring, notices: any NoticePresenting,
                navigator: @escaping @MainActor () -> any AppNavigating,
                revalidate: @escaping @MainActor () -> Void,
                center: NotificationCenter = DistributedNotificationCenter.default()) {
        self.hotkeys = hotkeys
        self.settings = settings
        self.notices = notices
        self.navigator = navigator
        self.revalidate = revalidate
        self.center = center
    }

    public var isRunning: Bool { stateToken != nil }

    public func start() {
        guard stateToken == nil else { return }
        for name in [Self.enabledSourcesChanged, Self.selectedSourceChanged] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.inputSourcesChanged() }
            })
        }
        stateToken = hotkeys.observeStates { [weak self] id, _ in
            guard id == Self.hotkeyID else { return }
            self?.evaluate()
        }
        // Sources may have changed since the hotkeys were declared.
        inputSourcesChanged()
    }

    public func stop() {
        observers.forEach { center.removeObserver($0) }
        observers = []
        stateToken?.cancel()
        stateToken = nil
    }

    /// Re-runs the clash check; the state observer then decides about the notice.
    public func inputSourcesChanged() {
        revalidate()
        evaluate()
    }

    /// True while `launcher.toggle` is in conflict with macOS's input-source shortcut.
    public var isInConflict: Bool {
        if case .conflict(let combo, .systemShortcutEnabled) = hotkeys.state(of: Self.hotkeyID),
           combo == Self.inputSourceCombo {
            return true
        }
        return false
    }

    /// Shows the notice once per conflict episode; ends the episode when the conflict clears.
    public func evaluate() {
        let shown = settings.get(.hotkeyInputSourceNoticeShown)
        if isInConflict {
            guard !shown else { return }
            settings.set(.hotkeyInputSourceNoticeShown, true)
            notices.show(makeNotice())
        } else if shown {
            settings.set(.hotkeyInputSourceNoticeShown, false)
            notices.dismiss(id: Self.noticeID)
        }
    }

    /// Moves the command bar to ⌃⌥⌘Space. If that key is taken too, Settings › Shortcuts opens so
    /// the command bar is never left without a shortcut without the user knowing.
    func useFallback() {
        if hotkeys.rebind(Self.hotkeyID, to: Self.fallbackCombo).isConflict {
            navigator().openSettings(.shortcuts)
        }
    }

    func makeNotice() -> Notice {
        Notice(
            id: Self.noticeID,
            title: "Shortcut given back to macOS",
            message: "⌃⌥Space now switches input sources in macOS. Use ⌃⌥⌘Space for the command bar?",
            symbol: "keyboard",
            actions: [
                Notice.Action(id: "useFallback", title: "Use ⌃⌥⌘Space", role: .primary) { [weak self] in
                    self?.useFallback()
                },
                Notice.Action(id: "choose", title: "Choose another…") { [weak self] in
                    self?.navigator().openSettings(.shortcuts)
                },
                Notice.Action(id: "notNow", title: "Not now", role: .cancel),
            ])
    }
}
