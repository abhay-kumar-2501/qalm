import Foundation
import AvionicsCore

struct AppEntry: Equatable, Sendable {
    let name: String
    let path: String
    let bundleID: String?
    var url: URL { URL(fileURLWithPath: path) }
}

/// In-memory index of installed apps, fed by one long-lived Spotlight query (through
/// `FileSearching.live`, so the shared running-query count sees it). Event-driven: the query
/// pushes a new snapshot when an app is installed or removed. Stopped by `stop()`.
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

    init(fileSearch: any FileSearching, scopes: [URL] = AppIndex.scopes()) {
        self.fileSearch = fileSearch
        self.scopes = scopes
    }

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        let stream = fileSearch.live(predicate: Self.predicate, scopes: scopes, limit: 5000)
        task = Task { [weak self] in
            for await hits in stream {
                guard let self, !Task.isCancelled else { return }
                self.apply(hits)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        apps = []
        bundleIDs = [:]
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
        apps = result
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
