import Foundation
import QalmCore

struct AppEntry: Equatable, Sendable {
    let name: String
    let path: String
    let bundleID: String?
    var url: URL { URL(fileURLWithPath: path) }
}

/// In-memory index of installed apps, fed by one long-lived Spotlight query (through
/// `FileSearching.live`, so the shared running-query count sees it). Event-driven: the query
/// pushes a new snapshot when an app is installed or removed. Stopped by `stop()`.
///
/// Spotlight can be off, still indexing or blocked, and then it returns nothing. When it has not
/// delivered any apps within `fallbackDelay` (or its query ends or comes back empty), the index
/// reads the scope folders directly, off the main thread, so the launcher never lists no apps.
/// `changes()` tells the open command bar to run the current query again when the list changes.
@MainActor final class AppIndex {
    static let predicate = "kMDItemContentType == \"com.apple.application-bundle\""

    static func scopes(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Applications", isDirectory: true),
         home.appendingPathComponent("Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
    }

    private(set) var apps: [AppEntry] = []
    private let fileSearch: any FileSearching
    private let scopes: [URL]
    private var task: Task<Void, Never>?
    private var bundleIDs: [String: String?] = [:]
    private let scanner: @Sendable ([URL]) -> [FileHit]
    private let fallbackDelay: Duration
    private var fallbackTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    /// True once Spotlight has delivered at least one app; the folder scan then stays idle.
    private var spotlightDelivered = false
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(fileSearch: any FileSearching, scopes: [URL] = AppIndex.scopes(),
         scanner: @escaping @Sendable ([URL]) -> [FileHit] = AppIndex.scanFolders,
         fallbackDelay: Duration = .seconds(2)) {
        self.fileSearch = fileSearch
        self.scopes = scopes
        self.scanner = scanner
        self.fallbackDelay = fallbackDelay
    }

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        spotlightDelivered = false
        let stream = fileSearch.live(predicate: Self.predicate, scopes: scopes, limit: 5000)
        task = Task { [weak self] in
            for await hits in stream {
                guard let self, !Task.isCancelled else { return }
                if hits.isEmpty {
                    self.spotlightDelivered = false
                    self.startFolderScan()
                } else {
                    self.spotlightDelivered = true
                    self.apply(hits)
                }
            }
            // The query ended on its own (it could not start): nothing will come from Spotlight.
            guard let self, !Task.isCancelled, !self.spotlightDelivered else { return }
            self.startFolderScan()
        }
        fallbackTask = Task { [weak self, delay = fallbackDelay] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.spotlightDelivered else { return }
            self.startFolderScan()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        scanTask?.cancel()
        scanTask = nil
        spotlightDelivered = false
        apps = []
        bundleIDs = [:]
    }

    /// Fires whenever the app list changes, so the open command bar can run its query again.
    /// The stream ends when its consumer is cancelled.
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.watchers[id] = nil }
        }
        return stream
    }

    /// Reads the scope folders on a background task and applies the result unless Spotlight
    /// delivered apps in the meantime.
    private func startFolderScan() {
        guard task != nil, scanTask == nil else { return }
        let scopes = scopes
        let scanner = scanner
        scanTask = Task { [weak self] in
            let hits = await Task.detached(priority: .utility) { scanner(scopes) }.value
            guard let self, !Task.isCancelled else { return }
            self.scanTask = nil
            guard self.task != nil, !self.spotlightDelivered else { return }
            self.apply(hits)
        }
    }

    /// Finds `.app` bundles under `scopes`, looking into plain subfolders (like Utilities) but not
    /// into bundles. Bounded depth keeps a pathological tree cheap.
    nonisolated static func scanFolders(_ scopes: [URL]) -> [FileHit] {
        var hits: [FileHit] = []
        let manager = FileManager.default
        for scope in scopes {
            guard let walker = manager.enumerator(
                at: scope, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if walker.level > 4 { walker.skipDescendants(); continue }
                guard url.pathExtension == "app" else { continue }
                hits.append(FileHit(url: url, displayName: url.deletingPathExtension().lastPathComponent,
                                    contentType: "com.apple.application-bundle", modified: nil))
            }
        }
        return hits
    }

    /// Replaces the index from a Spotlight snapshot.
    func apply(_ hits: [FileHit]) {
        var seen = Set<String>()
        var result: [AppEntry] = []
        // Visit user-facing locations first so duplicates resolve to the most obvious copy.
        for hit in hits.sorted(by: { Self.priority($0.url.path) < Self.priority($1.url.path) }) {
            let path = hit.url.path
            guard path.hasSuffix(".app"), !Self.isNested(path) else { continue }
            var name = hit.displayName
            if name.hasSuffix(".app") { name.removeLast(4) }
            let bundleID = bundleID(forPath: path)
            let key = bundleID ?? name.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(AppEntry(name: name, path: path, bundleID: bundleID))
        }
        guard result != apps else { return }
        apps = result
        for watcher in watchers.values { watcher.yield() }
    }

    /// Apps inside other apps (helpers, embedded tools) are not launchable targets.
    static func isNested(_ path: String) -> Bool {
        let body = path.dropLast(4)   // strip the trailing ".app"
        return body.contains(".app/")
    }

    private static func priority(_ path: String) -> Int {
        if path.hasPrefix("/Applications/") { return 0 }
        if path.hasPrefix("/System/Applications/") { return 2 }
        if path.hasPrefix("/System/") { return 3 }
        return 1
    }

    private func bundleID(forPath path: String) -> String? {
        if let cached = bundleIDs[path] { return cached }
        let id = Bundle(path: path)?.bundleIdentifier
        bundleIDs[path] = .some(id)
        return id
    }
}
