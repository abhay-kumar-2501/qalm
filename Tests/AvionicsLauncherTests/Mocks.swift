import Foundation
import AvionicsCore
@testable import AvionicsLauncher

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

@MainActor final class MockConfirm: ConfirmationPresenting {
    var answer = false
    var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
}

@MainActor final class MockPermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        ObservationToken {}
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

@MainActor final class MockScripts: ScriptRunning {
    var outcomes: [String: ScriptOutcome] = [:]
    var ran: [String] = []
    func run(_ source: String) -> ScriptOutcome {
        ran.append(source)
        return outcomes[source] ?? .ok("")
    }
}

@MainActor final class MockProcesses: ProcessLaunching {
    var launched: [(String, [String])] = []
    func launch(_ path: String, arguments: [String]) throws { launched.append((path, arguments)) }
}

@MainActor final class MockNotifier: UserNotifying {
    var reports: [(title: String, message: String, permission: Permission?)] = []
    func report(title: String, message: String, settingsFor permission: Permission?) {
        reports.append((title, message, permission))
    }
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
