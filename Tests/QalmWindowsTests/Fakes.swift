import AppKit
import QalmCore
import SwiftUI
@testable import QalmWindows

// MARK: - Screen layouts (AppKit coordinates, primary first)

enum Layouts {
    /// MacBook Air built-in display, notch menu bar (37 pt), Dock at the bottom (70 pt).
    static let builtIn = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                    visibleFrame: CGRect(x: 0, y: 70, width: 1470, height: 849))
    /// 2560x1440 external to the right of the built-in display, bottom edge 200 pt lower,
    /// 24 pt menu bar, no Dock.
    static let externalRight = ScreenInfo(frame: CGRect(x: 1470, y: -200, width: 2560, height: 1440),
                                          visibleFrame: CGRect(x: 1470, y: -200, width: 2560, height: 1416))
    /// 14-inch built-in display (notch menu bar 38 pt) with the Dock on the left (80 pt).
    static let builtInDockLeft = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                            visibleFrame: CGRect(x: 80, y: 0, width: 1432, height: 944))
    /// 1920x1080 (a 1x display: different scale from the Retina built-in) above the built-in,
    /// offset 204 pt to the left, 24 pt menu bar.
    static let externalAbove = ScreenInfo(frame: CGRect(x: -204, y: 982, width: 1920, height: 1080),
                                          visibleFrame: CGRect(x: -204, y: 982, width: 1920, height: 1056))

    static let single = [builtIn]
    static let sideBySide = [builtIn, externalRight]
    static let stacked = [builtInDockLeft, externalAbove]
    static let all: [(name: String, screens: [ScreenInfo])] = [
        ("single", single), ("external right", sideBySide), ("external above", stacked),
    ]
}

// MARK: - Snapping fakes

@MainActor final class FakeWindow: SnappableWindow {
    enum Call: Equatable { case position(CGPoint), size(CGSize) }

    var current: CGRect
    var isFullScreen = false
    var canSetPosition = true
    var canSetSize = true
    var minSize = CGSize.zero
    /// Terminal-style sizing: sizes snap down to whole cells.
    var cell: CGSize?
    /// The app answers no frame (e.g. hung).
    var answersFrame = true
    private(set) var calls: [Call] = []
    private(set) var frameChangeGroups = 0

    init(_ frame: CGRect) { current = frame }

    func frame() -> CGRect? { answersFrame ? current : nil }

    func setPosition(_ origin: CGPoint) -> Bool {
        calls.append(.position(origin))
        current.origin = origin
        return true
    }

    func setSize(_ size: CGSize) -> Bool {
        calls.append(.size(size))
        var w = max(size.width, minSize.width), h = max(size.height, minSize.height)
        if let cell {
            w = (w / cell.width).rounded(.down) * cell.width
            h = (h / cell.height).rounded(.down) * cell.height
        }
        current.size = CGSize(width: w, height: h)
        return true
    }

    func isSameWindow(as other: any SnappableWindow) -> Bool { other === self }

    func performFrameChanges(_ changes: () -> Void) {
        frameChangeGroups += 1
        changes()
    }
}

@MainActor final class FakeWindowProvider: WindowProviding {
    var window: FakeWindow?
    /// Windows by app, for the command bar's target app.
    var windowsByPID: [pid_t: FakeWindow] = [:]
    private(set) var requestedPIDs: [pid_t?] = []
    init(_ window: FakeWindow?) { self.window = window }
    func focusedWindow() -> (any SnappableWindow)? { window }
    func focusedWindow(of pid: pid_t?) -> (any SnappableWindow)? {
        requestedPIDs.append(pid)
        guard let pid else { return window }
        return windowsByPID[pid]
    }
}

@MainActor final class FakeScreens: ScreenProviding {
    var screens: [ScreenInfo]
    init(_ screens: [ScreenInfo]) { self.screens = screens }
}

// MARK: - Switcher fakes

@MainActor final class FakeSwitchable: SwitchableWindow {
    let name: String
    private(set) var focusCount = 0
    /// What the extra keys answer.
    var closes = true
    var minimizes = true
    var hides = true
    private(set) var closeCount = 0
    private(set) var minimizeCalls: [Bool] = []
    private(set) var hideCount = 0
    init(_ name: String) { self.name = name }
    func focus() { focusCount += 1 }
    func close() -> Bool {
        closeCount += 1
        return closes
    }
    func setMinimized(_ minimized: Bool) -> Bool {
        minimizeCalls.append(minimized)
        return minimizes
    }
    func hideApp() -> Bool {
        hideCount += 1
        return hides
    }
}

@MainActor final class FakeEnumerator: WindowEnumerating {
    var entries: [(row: SwitcherRow, window: any SwitchableWindow)]
    private(set) var calls = 0
    init(_ entries: [(row: SwitcherRow, window: any SwitchableWindow)]) { self.entries = entries }
    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)] {
        calls += 1
        return entries
    }
}

@MainActor final class FakePresenter: SwitcherPresenting {
    private(set) var showCount = 0
    private(set) var hideCount = 0
    private(set) var callbacks: SwitcherCallbacks?
    private(set) var lastModel: SwitcherViewModel?
    func show(_ model: SwitcherViewModel, callbacks: SwitcherCallbacks) {
        showCount += 1
        lastModel = model
        self.callbacks = callbacks
    }
    func hide() {
        hideCount += 1
        // Mirrors the live panel: closing reports back through `closed`.
        let callbacks = self.callbacks
        self.callbacks = nil
        callbacks?.closed()
    }
}

@MainActor final class FakeModifiers: ModifierStateProviding {
    var controlOrOptionHeld: Bool
    init(held: Bool) { controlOrOptionHeld = held }
}

// MARK: - AppContext fakes

@MainActor final class FakeHotkeys: HotkeyRegistering {
    private(set) var descriptors: [HotkeyDescriptor] = []
    private var handlers: [HotkeyID: @MainActor () -> Void] = [:]

    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        descriptors.append(descriptor)
        handlers[descriptor.id] = handler
    }
    func fire(_ id: HotkeyID) { handlers[id]?() }
    /// States the test wants `state(of:)` to report; everything else is unbound.
    var states: [HotkeyID: HotkeyState] = [:]
    func state(of id: HotkeyID) -> HotkeyState { states[id] ?? .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { descriptors.map { ($0, state(of: $0.id)) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

/// Defaults until a test sets a value.
@MainActor final class FakeSettings: SettingsStoring {
    private var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class FakePermissions: PermissionChecking {
    var accessibility: PermissionStatus = .granted
    var screenRecording: PermissionStatus = .denied
    private(set) var requests: [Permission] = []
    func status(_ permission: Permission) -> PermissionStatus {
        permission == .accessibility ? accessibility : (permission == .screenRecording ? screenRecording : .granted)
    }
    func request(_ permission: Permission) { requests.append(permission) }
    private(set) var settingsOpened: [Permission] = []
    func openSystemSettings(for permission: Permission) { settingsOpened.append(permission) }
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    var answer = false
    private(set) var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> {
        AsyncStream { $0.finish() }
    }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode: Bool { false }
    var isScreenAsleepOrLocked: Bool { false }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

/// Keeps every posted activity (the real centre keeps transients only while the Island listens).
@MainActor final class FakeActivities: ActivityPosting {
    private(set) var current: [Activity] = []
    func post(_ activity: Activity) {
        if let i = current.firstIndex(where: { $0.id == activity.id }) {
            current[i] = activity
        } else {
            current.append(activity)
        }
    }
    func end(id: String) { current.removeAll { $0.id == id } }
    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

@MainActor struct FeatureHarness {
    let hotkeys = FakeHotkeys()
    let settings = FakeSettings()
    let permissions = FakePermissions()
    let confirm = FakeConfirm()
    let navigator = NoAppNavigation()
    let activities = FakeActivities()
    let notices = RecordingNoticePresenter()
    let context: AppContext

    init() {
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(),
                             permissions: permissions, commandBar: FakeCommandBar(), confirm: confirm,
                             keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(),
                             fileSearch: FakeFileSearch(), power: FakePower(), log: Log(),
                             navigator: navigator, activities: activities, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

// MARK: - Layout fakes

@MainActor final class FakeLayoutEnumerator: LayoutWindowEnumerating {
    var entries: [(info: LayoutWindowInfo, window: FakeWindow)] = []
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)] {
        entries.map { ($0.info, $0.window) }
    }
    @discardableResult
    func add(_ bundleID: String, order: Int = 0, _ frame: CGRect, onScreen: Bool = true,
             minimized: Bool = false, title: String = "", number: Int? = nil) -> FakeWindow {
        let window = FakeWindow(frame)
        entries.append((LayoutWindowInfo(bundleID: bundleID, order: order, frame: frame, isOnScreen: onScreen,
                                         isMinimized: minimized, title: title, windowNumber: number), window))
        return window
    }
}

@MainActor final class FakeNamePrompter: LayoutNamePrompting {
    var answer: String?
    private(set) var suggestions: [String] = []
    func askName(suggestion: String) async -> String? {
        suggestions.append(suggestion)
        return answer
    }
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qalm-windows-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
