import AppKit
import Foundation
import QalmCore
@testable import QalmIsland

/// An `AppContext` built from fakes only: in-memory settings, a scripted sensor hub, recorded
/// notices and navigation. Nothing touches the file system, the Keychain or the screen.
@MainActor struct ReadoutContextHarness {
    let settings = InMemorySettings()
    let hub: FakeSensorHub
    let notices = RecordingNoticePresenter()
    let navigator = NoAppNavigation()
    let permissions = HarnessPermissions()
    let context: AppContext

    /// `power`, `activities` and `verbs` default to a never-locked power fake, Core's bus and Core's
    /// registry; the Island's tests pass their own.
    init(catalog: [MetricDescriptor] = Array(defaultDescriptors().values), power: (any PowerStateProviding)? = nil,
         activities: (any ActivityPosting)? = nil, verbs: (any VerbRegistering)? = nil) {
        hub = FakeSensorHub(catalog: catalog)
        context = AppContext(hotkeys: HarnessHotkeys(), settings: settings, secrets: HarnessSecrets(),
                             permissions: permissions, commandBar: HarnessCommandBar(),
                             confirm: HarnessConfirm(), keystrokes: HarnessKeystrokes(),
                             pasteboardGuard: PasteboardGuard(), fileSearch: HarnessFileSearch(),
                             power: power ?? HarnessPower(), log: Log(), navigator: navigator, sensors: hub,
                             activities: activities, verbs: verbs, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }
}

@MainActor private final class HarnessHotkeys: HotkeyRegistering {
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {}
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { [] }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

private struct HarnessSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

/// Records requests and Settings openings; `send` plays a status change to observers.
@MainActor final class HarnessPermissions: PermissionChecking {
    private(set) var requests: [Permission] = []
    private(set) var settingsOpened: [Permission] = []
    private var handlers: [@MainActor (Permission, PermissionStatus) -> Void] = []
    func status(_ permission: Permission) -> PermissionStatus { .granted }
    func request(_ permission: Permission) { requests.append(permission) }
    func openSystemSettings(for permission: Permission) { settingsOpened.append(permission) }
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        handlers.append(onChange)
        return ObservationToken {}
    }
    func send(_ permission: Permission, _ status: PermissionStatus) { handlers.forEach { $0(permission, status) } }
}

@MainActor private final class HarnessCommandBar: CommandBarHosting {
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor private final class HarnessConfirm: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { false }
}

@MainActor private final class HarnessKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor private final class HarnessFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor private final class HarnessPower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode: Bool { false }
    var isScreenAsleepOrLocked: Bool { false }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

/// A menu bar that is never hidden, for the readout's tests: no window server read.
@MainActor final class FakeMenuBarPresence: MenuBarPresenceReading {
    var hidden = false
    func refresh(_ ready: @escaping @MainActor @Sendable () -> Void) { ready() }
    func isMenuBarHidden(displayFrame: CGRect) -> Bool { hidden }
}

extension MenuBarReadoutController.Host {
    /// Fakes only: a private status bar and notification centers, no displays, a fake menu bar.
    @MainActor static func fake() -> MenuBarReadoutController.Host {
        .init(presence: FakeMenuBarPresence(), statusBar: NSStatusBar(), screenCenter: NotificationCenter(),
              workspaceCenter: NotificationCenter(), screens: { [] })
    }
}
