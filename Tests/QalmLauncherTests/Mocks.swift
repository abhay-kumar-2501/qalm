import AppKit
import Foundation
import QalmCore
@testable import QalmLauncher

@MainActor final class MockConfirm: ConfirmationPresenting {
    var answer = false
    var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
}

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    var declared: [HotkeyDescriptor] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { declared.append(descriptor) }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeActivities: ActivityPosting {
    var posted: [Activity] = []
    var ended: [String] = []
    func post(_ activity: Activity) { posted.append(activity) }
    func end(id: String) { ended.append(id) }
    var current: [Activity] { posted }
    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeWorkspace: WorkspaceOpening {
    var opened: [(url: URL, bundleID: String?)] = []
    var launchedApps: [URL] = []
    var succeeds = true
    func open(_ url: URL, withAppBundleID bundleID: String?) async -> Bool {
        opened.append((url, bundleID))
        return succeeds
    }
    func openApplication(at url: URL) async -> Bool {
        launchedApps.append(url)
        return succeeds
    }
}

/// Records requests; never starts a process.
final class FakeScriptRunner: ScriptProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ScriptRunRequest] = []
    private var stored = ScriptRunResult(output: "hello\nworld\n", truncated: false, exitCode: 0, signal: nil,
                                         duration: 0.01, timedOut: false, stopped: false, launchError: nil)
    var result: ScriptRunResult {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    var requests: [ScriptRunRequest] { lock.withLock { recorded } }
    func run(_ request: ScriptRunRequest) async -> ScriptRunResult {
        lock.withLock {
            recorded.append(request)
            return stored
        }
    }
}

@MainActor final class FakeOutputPresenter: ScriptOutputPresenting {
    var shown: [ScriptRunModel] = []
    var closed = 0
    func show(_ model: ScriptRunModel) { shown.append(model) }
    func closeAll() { closed += 1 }
}

/// A unique private pasteboard name: tests never touch the user's clipboard.
func privatePasteboardName() -> NSPasteboard.Name {
    NSPasteboard.Name("dev.qalm.tests.\(UUID().uuidString)")
}

/// A temp directory owned by the current user (symlinks resolved), removed by the caller.
func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qalm-launcher-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    // realpath, not resolvingSymlinksInPath: the latter keeps /var instead of /private/var.
    guard let resolved = realpath(url.path, nil) else { return url }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
}

/// Writes a script with the given permissions.
@discardableResult
func writeScript(_ text: String, named name: String, in folder: URL, permissions: Int = 0o700) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    return url
}

@MainActor func command(_ text: String, host: (any CommandBarHosting)? = nil,
                        targetApp: NSRunningApplication? = nil) -> CommandContext {
    CommandContext(query: CommandQuery(text: text, sequence: 1), host: host ?? MockHost(), targetApp: targetApp)
}

@MainActor final class MockFileSearch: FileSearching {
    var searchHits: [FileHit] = []
    var searches: [(predicate: String, scopes: [URL], limit: Int)] = []
    var liveStarted = 0
    private(set) var liveRunning = 0
    var liveContinuations: [AsyncStream<[FileHit]>.Continuation] = []

    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] {
        searches.append((predicate, scopes, limit))
        return searchHits
    }

    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> {
        liveStarted += 1
        liveRunning += 1
        let (stream, continuation) = AsyncStream<[FileHit]>.makeStream()
        liveContinuations.append(continuation)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.liveRunning -= 1 }
        }
        return stream
    }
}

@MainActor final class MockKeystrokes: KeystrokePosting {
    var posted: [SyntheticKeystroke] = []
    var error: (any Error)?
    /// Whether the host was hidden when the key was posted.
    var hostVisibleAtPost: (@MainActor () -> Bool)?
    var visibleWhenPosted: [Bool] = []
    func post(_ keystroke: SyntheticKeystroke) throws {
        visibleWhenPosted.append(hostVisibleAtPost?() ?? false)
        if let error { throw error }
        posted.append(keystroke)
    }
}

@MainActor final class MockHost: CommandBarHosting {
    var isVisible = true
    var hideCount = 0
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) { isVisible = true }
    func hide() { isVisible = false; hideCount += 1 }
}

@MainActor final class MockPrompter: NamePrompting {
    var name: String?
    var suggestions: [String] = []
    func askName(suggestion: String) async -> String? {
        suggestions.append(suggestion)
        return name
    }
}

/// Collects every snapshot a provider yields for a query.
@MainActor func collect(_ provider: any CommandProvider, _ text: String, sequence: UInt64 = 1) async -> [[CommandItem]] {
    var snapshots: [[CommandItem]] = []
    for await items in provider.results(for: CommandQuery(text: text, sequence: sequence)) {
        snapshots.append(items)
    }
    return snapshots
}

func isDismiss(_ outcome: CommandOutcome) -> Bool {
    if case .dismiss = outcome { return true }
    return false
}

func hit(_ path: String, name: String? = nil, type: String? = nil, modified: Date? = nil) -> FileHit {
    let url = URL(fileURLWithPath: path)
    return FileHit(url: url, displayName: name ?? url.lastPathComponent, contentType: type, modified: modified)
}
