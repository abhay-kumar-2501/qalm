import AppKit
import Foundation
import QalmCore
@testable import QalmCapture

// Fakes for an AppContext that touches nothing real: no Keychain, no pasteboard, no settings file.

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    var declared: [HotkeyDescriptor] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { declared.append(descriptor) }
    /// States a test wants `state(of:)` to report; everything else is unbound.
    var states: [HotkeyID: HotkeyState] = [:]
    func state(of id: HotkeyID) -> HotkeyState { states[id] ?? .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, state(of: $0.id)) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakePermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    private(set) var openedSettings: [Permission] = []
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .denied }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    var isVisible = false
    private(set) var prefills: [String?] = []
    private(set) var hideCount = 0
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) { isVisible = true; prefills.append(prefill) }
    func hide() { isVisible = false; hideCount += 1 }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    var posted: [SyntheticKeystroke] = []
    var error: (any Error)?
    func post(_ keystroke: SyntheticKeystroke) throws {
        if let error { throw error }
        posted.append(keystroke)
    }
}

@MainActor final class FakeConfirmer: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { true }
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor struct Rig {
    let context: AppContext
    let settings = FakeSettings()
    let hotkeys = FakeHotkeys()
    let permissions = FakePermissions()
    let commandBar = FakeCommandBar()
    let keystrokes = FakeKeystrokes()
    let notices = RecordingNoticePresenter()
    let activities = ActivityCenter()
    let pasteboardGuard = PasteboardGuard()
    /// A private named pasteboard: tests never touch the user's general pasteboard.
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.qalm.tests.\(UUID().uuidString)"))

    init() {
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(), permissions: permissions,
                             commandBar: commandBar, confirm: FakeConfirmer(), keystrokes: keystrokes,
                             pasteboardGuard: pasteboardGuard, fileSearch: FakeFileSearch(), power: FakePower(),
                             log: Log(), activities: activities, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }

    func tearDown() { pasteboard.releaseGlobally() }
}

/// A temp directory removed by the caller.
func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-capture-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A fake host for running command actions.
@MainActor func makeCommandContext(host: FakeCommandBar, text: String = "") -> CommandContext {
    CommandContext(query: CommandQuery(text: text, sequence: 1), host: host, targetApp: nil)
}

@MainActor final class FakeSampler: ColorSampling {
    var next: NSColor?
    private(set) var picks = 0
    func pick(_ completion: @escaping @MainActor (NSColor?) -> Void) {
        picks += 1
        completion(next)
    }
}

@MainActor final class FakeRecognizer: TextRecognizing {
    var lines: [OCRText.Line] = []
    private(set) var imagesRead = 0
    private(set) var lastSize: CGSize?
    func recognize(_ image: CGImage) async -> [OCRText.Line] {
        imagesRead += 1
        lastSize = CGSize(width: image.width, height: image.height)
        return lines
    }
}

@MainActor final class FakeGrabber: ScreenGrabbing {
    var image: CGImage?
    private(set) var captures = 0
    func captureDisplayUnderPointer() async -> CapturedScreen? {
        captures += 1
        guard let image else { return nil }
        return CapturedScreen(image: image, screen: nil)
    }
}

@MainActor final class FakeSelector: RegionSelecting {
    var result: (selection: CGRect, viewSize: CGSize)?
    private(set) var cancelled = false
    func select(in captured: CapturedScreen) async -> (selection: CGRect, viewSize: CGSize)? { result }
    func cancel() { cancelled = true }
}

func makeImage(width: Int, height: Int) -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}
