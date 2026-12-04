import AppKit
import Foundation
import QalmCore
import Synchronization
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
    /// States a test wants `state(of:)` to report; everything else is unbound.
    var states: [HotkeyID: HotkeyState] = [:]
    func state(of id: HotkeyID) -> HotkeyState { states[id] ?? .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, state(of: $0.id)) } }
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
    private var countWaiters: [(count: Int, waiter: CheckedContinuation<Void, Never>)] = []
    var requests: [ScriptRunRequest] { lock.withLock { recorded } }
    func run(_ request: ScriptRunRequest) async -> ScriptRunResult {
        let (result, ready) = lock.withLock {
            recorded.append(request)
            let count = recorded.count
            let ready = countWaiters.filter { $0.count <= count }.map(\.waiter)
            countWaiters.removeAll { $0.count <= count }
            return (stored, ready)
        }
        ready.forEach { $0.resume() }
        return result
    }

    /// Returns once `count` runs were requested: the signal for runs started on a task of their own.
    /// Also returns when the waiting test is cancelled (its time limit ran out).
    func waitForRequests(_ count: Int) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let ready = lock.withLock {
                    if recorded.count >= count || Task.isCancelled { return true }
                    countWaiters.append((count, c))
                    return false
                }
                if ready { c.resume() }
            }
        } onCancel: {
            let waiters = lock.withLock {
                let waiters = countWaiters.map(\.waiter)
                countWaiters = []
                return waiters
            }
            waiters.forEach { $0.resume() }
        }
    }
}

@MainActor final class FakeOutputPresenter: ScriptOutputPresenting {
    var shown: [ScriptRunModel] = []
    var shownInBackground: [ScriptRunModel] = []
    var closed = 0
    func show(_ model: ScriptRunModel) { shown.append(model) }
    func showInBackground(_ model: ScriptRunModel) { shownInBackground.append(model) }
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
    /// One feed per `live` call, in order.
    private(set) var liveFeeds: [FakeLiveFeed] = []
    var liveStarted: Int { liveFeeds.count }
    /// Live queries whose consumer has not ended yet. Exact as soon as `FakeLiveFeed.ended()`
    /// returns: no main-actor hop is involved.
    var liveRunning: Int { liveFeeds.filter { !$0.isEnded }.count }

    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] {
        searches.append((predicate, scopes, limit))
        return searchHits
    }

    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> {
        let feed = FakeLiveFeed()
        liveFeeds.append(feed)
        return feed.stream
    }
}

/// A live query driven by the test, with explicit completion signals instead of polling:
/// `send` returns once the consumer has handled the snapshot (it came back for the next one),
/// `ended()` returns once the consumer stopped listening (cancelled). Both also return when the
/// waiting test is cancelled, so a suite's time limit turns a missing signal into a failure.
///
/// The stream is pull-based (`AsyncStream(unfolding:)`), so each `next()` of the consumer is
/// observed. Nothing here depends on how quickly the main actor gets to the consumer.
final class FakeLiveFeed: Sendable {
    private struct State {
        var queued: [[FileHit]] = []
        var consumer: CheckedContinuation<[FileHit]?, Never>?
        var sent = 0
        var pulls = 0
        var ended = false
        var pullWaiters: [(pulls: Int, waiter: CheckedContinuation<Void, Never>)] = []
        var endWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var stream: AsyncStream<[FileHit]> {
        // A consumer cancelled before its first `next()` never reaches `next()` here: the
        // stream's own onCancel is what reports that.
        AsyncStream(unfolding: { [self] in await next() }, onCancel: { [self] in end() })
    }

    var isEnded: Bool { state.withLock { $0.ended } }

    /// Queues a snapshot without waiting for the consumer.
    func push(_ hits: [FileHit]) { _ = enqueue(hits) }

    /// Queues a snapshot and returns once the consumer has handled it (or stopped listening).
    func send(_ hits: [FileHit]) async {
        let number = enqueue(hits)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { s -> Bool in
                    // The consumer handled snapshot n when it asks for snapshot n + 1.
                    if s.ended || s.pulls > number || Task.isCancelled { return true }
                    s.pullWaiters.append((number + 1, c))
                    return false
                }
                if ready { c.resume() }
            }
        } onCancel: {
            releaseWaiters()
        }
    }

    /// Returns once the consumer stopped listening.
    func ended() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let done = state.withLock { s -> Bool in
                    if s.ended || Task.isCancelled { return true }
                    s.endWaiters.append(c)
                    return false
                }
                if done { c.resume() }
            }
        } onCancel: {
            releaseWaiters()
        }
    }

    /// A waiting test was cancelled (its time limit ran out): let it finish and fail.
    private func releaseWaiters() {
        let waiters = state.withLock { s in
            let waiters = s.endWaiters + s.pullWaiters.map(\.waiter)
            s.endWaiters = []
            s.pullWaiters = []
            return waiters
        }
        waiters.forEach { $0.resume() }
    }

    private func enqueue(_ hits: [FileHit]) -> Int {
        let (number, consumer) = state.withLock { s -> (Int, CheckedContinuation<[FileHit]?, Never>?) in
            s.sent += 1
            if let consumer = s.consumer {
                s.consumer = nil
                return (s.sent, consumer)
            }
            s.queued.append(hits)
            return (s.sent, nil)
        }
        consumer?.resume(returning: hits)
        return number
    }

    /// The consumer's `next()`.
    private func next() async -> [FileHit]? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<[FileHit]?, Never>) in
                let (now, ready): ([FileHit]??, [CheckedContinuation<Void, Never>]) = state.withLock { s in
                    s.pulls += 1
                    let pulls = s.pulls
                    let ready = s.pullWaiters.filter { $0.pulls <= pulls }.map(\.waiter)
                    s.pullWaiters.removeAll { $0.pulls <= pulls }
                    if s.ended || Task.isCancelled { return (.some(nil), ready) }
                    if !s.queued.isEmpty { return (.some(s.queued.removeFirst()), ready) }
                    s.consumer = c
                    return (nil, ready)
                }
                ready.forEach { $0.resume() }
                if let now { c.resume(returning: now) }
            }
        } onCancel: {
            end()
        }
    }

    private func end() {
        let (consumer, waiters) = state.withLock { s -> (CheckedContinuation<[FileHit]?, Never>?, [CheckedContinuation<Void, Never>]) in
            guard !s.ended else { return (nil, []) }
            s.ended = true
            let consumer = s.consumer
            s.consumer = nil
            let waiters = s.endWaiters + s.pullWaiters.map(\.waiter)
            s.endWaiters = []
            s.pullWaiters = []
            return (consumer, waiters)
        }
        consumer?.resume(returning: nil)
        waiters.forEach { $0.resume() }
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

/// Collects every snapshot a provider yields for a query.
@MainActor func collect(_ provider: any CommandProvider, _ text: String, sequence: UInt64 = 1, once: Bool = false) async -> [[CommandItem]] {
    var snapshots: [[CommandItem]] = []
    for await items in provider.results(for: CommandQuery(text: text, sequence: sequence, once: once)) {
        snapshots.append(items)
    }
    return snapshots
}

/// The first snapshot a provider yields for a query, for providers whose stream stays open
/// while the bar is open (the apps provider re-yields when the index changes).
@MainActor func firstSnapshot(_ provider: any CommandProvider, _ text: String) async -> [CommandItem] {
    for await items in provider.results(for: CommandQuery(text: text, sequence: 1)) { return items }
    return []
}

func isDismiss(_ outcome: CommandOutcome) -> Bool {
    if case .dismiss = outcome { return true }
    return false
}

func isKeepOpen(_ outcome: CommandOutcome) -> Bool {
    if case .keepOpen = outcome { return true }
    return false
}

func replacement(_ outcome: CommandOutcome) -> String? {
    if case .replaceQuery(let text) = outcome { return text }
    return nil
}

func hit(_ path: String, name: String? = nil, type: String? = nil, modified: Date? = nil) -> FileHit {
    let url = URL(fileURLWithPath: path)
    return FileHit(url: url, displayName: name ?? url.lastPathComponent, contentType: type, modified: modified)
}

/// The target app is always in front at once.
@MainActor final class FakeFrontmost: FrontmostAppWatching {
    var frontmostPID: pid_t? = 1
    var frontmostBundleID: String? = "com.example.editor"
    var comesForward = true
    func activate(pid: pid_t) { if comesForward { frontmostPID = pid } }
    func waitUntilFrontmost(pid: pid_t?, timeout: Duration) async -> Bool { comesForward }
    func waitUntilNoOwnKeyWindow(timeout: Duration) async {}
}

/// A `PasteBack` on a private pasteboard that never touches the real frontmost app; the
/// clipboard restore waits an hour (tests read the pasted content).
@MainActor func testPasteBack(keys: MockKeystrokes, name: NSPasteboard.Name, guard pasteboardGuard: PasteboardGuard = PasteboardGuard(),
                              notices: (any NoticePresenting)? = nil, trusted: Bool = true) -> PasteBack {
    PasteBack(pasteboard: NSPasteboard(name: name), keystrokes: keys, pasteboardGuard: pasteboardGuard, notices: notices,
              isTrusted: { trusted }, frontmost: FakeFrontmost(), sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
}
