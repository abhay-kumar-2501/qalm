import Foundation
internal import QalmCoreObjC

public struct FileHit: Sendable, Hashable {
    public let url: URL
    public let displayName: String
    public let contentType: String?
    public let modified: Date?
    public init(url: URL, displayName: String, contentType: String?, modified: Date?) {
        self.url = url
        self.displayName = displayName
        self.contentType = contentType
        self.modified = modified
    }
}

@MainActor public protocol FileSearching: AnyObject {
    /// One-shot Spotlight search with NSMetadataQuery. `predicate` is a metadata-query format string.
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit]
    /// Live search. Yields a full snapshot after the initial gather and after every update.
    /// The query stops when the stream's consumer is cancelled.
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]>
}

/// Spotlight search through `NSMetadataQuery` on the main run loop. `search` stops gathering once
/// it holds `candidateFactor` times the limit, then sorts those by modification date and returns
/// the newest `limit` (so the newest of a huge result set can be missed only if it is not among
/// the first candidates Spotlight delivers). `live` snapshots are sorted by Spotlight itself. An empty `scopes` array searches the user's home folder.
///
/// Predicates use the Spotlight metadata query syntax, e.g. `kMDItemDisplayName == "*report*"cd`
/// (`cd` after the closing quote: case and diacritic insensitive; `*` is the wildcard).
/// `LIKE[cd]` is `NSPredicate` format syntax and is a syntax error here.
/// Escape user text with `FileSearch.escape(_:)` before embedding it in quotes.
///
/// A malformed predicate string never crashes: `NSPredicate(fromMetadataQueryString:)` raises an
/// Objective-C exception on a syntax error, so parsing goes through `metadataPredicate(from:)`,
/// which catches it. `search` then returns no hits and `live` finishes without yielding.
@MainActor public final class FileSearch: FileSearching {
    /// Number of `NSMetadataQuery` objects this instance is running (Diagnostics, acceptance checks).
    public private(set) var runningQueryCount = 0

    public init() {}

    public func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] {
        guard let query = makeQuery(predicate: predicate, scopes: scopes) else { return [] }
        let run = QueryRun(query: query)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[FileHit], Never>) in
                guard !run.isCompleted, !Task.isCancelled else {
                    continuation.resume(returning: [])
                    return
                }
                run.onComplete = { empty in
                    let hits = empty ? [] : Self.hits(from: query, limit: limit)
                    self.stop(run)
                    continuation.resume(returning: hits)
                }
                run.observe(NSNotification.Name.NSMetadataQueryDidFinishGathering) { run.complete(empty: false) }
                // Stop once there are plenty of candidates: gathering every match in the home
                // folder is what makes Spotlight (mds) and qalm spin while the user types.
                run.observe(NSNotification.Name.NSMetadataQueryGatheringProgress) {
                    if Self.hasEnough(resultCount: query.resultCount, limit: limit) { run.complete(empty: false) }
                }
                start(run)
            }
        } onCancel: {
            Task { @MainActor in run.complete(empty: true) }
        }
    }

    public func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> {
        let (stream, continuation) = AsyncStream<[FileHit]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard let query = makeQuery(predicate: predicate, scopes: scopes) else {
            continuation.finish()
            return stream
        }
        let box = QueryRun(query: query)
        let publish: @MainActor @Sendable () -> Void = {
            query.disableUpdates()
            let hits = Self.hits(from: query, limit: limit)
            query.enableUpdates()
            continuation.yield(hits)
        }
        box.observe(NSNotification.Name.NSMetadataQueryDidFinishGathering, publish)
        box.observe(NSNotification.Name.NSMetadataQueryDidUpdate, publish)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.stop(box) }
        }
        start(box)
        if !box.started { continuation.finish() }
        return stream
    }

    /// Parses a metadata query string without risking an Objective-C exception. Nil when the
    /// string is empty or not valid metadata query syntax. Use this, never
    /// `NSPredicate(fromMetadataQueryString:)` directly, for any string that came from a user,
    /// a file or a model.
    public nonisolated static func metadataPredicate(from string: String) -> NSPredicate? {
        QalmMetadataPredicateFromString(string)
    }

    /// True when `string` is a valid metadata query string (see `metadataPredicate(from:)`).
    public nonisolated static func isValidPredicate(_ string: String) -> Bool {
        metadataPredicate(from: string) != nil
    }

    /// Escapes `"`, `\`, `*` and `?` for use inside a quoted metadata-query string.
    public nonisolated static func escape(_ text: String) -> String {
        var out = ""
        for ch in text {
            if ch == "\"" || ch == "\\" || ch == "*" || ch == "?" { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    // MARK: Internals

    private func makeQuery(predicate: String, scopes: [URL]) -> NSMetadataQuery? {
        guard let nsPredicate = Self.metadataPredicate(from: predicate) else { return nil }
        let query = NSMetadataQuery()
        query.predicate = nsPredicate
        query.searchScopes = scopes.isEmpty ? [NSMetadataQueryUserHomeScope] : scopes
        query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        query.notificationBatchingInterval = 0.25
        return query
    }

    private func start(_ run: QueryRun) {
        guard !run.started else { return }
        run.started = true
        if let predicate = run.query.predicate, QalmMetadataQueryStart(run.query, predicate) {
            runningQueryCount += 1
        } else {
            run.started = false
            run.complete(empty: true)
        }
    }

    private func stop(_ run: QueryRun) {
        run.removeObservers()
        guard run.started else { return }
        run.started = false
        run.query.stop()
        runningQueryCount -= 1
    }

    /// Results read per wanted result: Spotlight delivers them in batches that are not in date
    /// order across batches, so the newest are picked from a larger window.
    nonisolated static let candidateFactor = 10

    /// True once a gathering query holds enough candidates to pick the newest `limit` from.
    nonisolated static func hasEnough(resultCount: Int, limit: Int) -> Bool {
        limit > 0 && resultCount >= limit * candidateFactor
    }

    /// The newest `limit` of the first `limit * candidateFactor` of `resultCount` results, asking
    /// `item` for one index at a time, so a huge result set is never walked in full.
    nonisolated static func hits(resultCount: Int, limit: Int, item: (Int) -> FileHit?) -> [FileHit] {
        guard limit > 0 else { return [] }
        var candidates: [FileHit] = []
        let count = min(resultCount, limit * candidateFactor)
        candidates.reserveCapacity(count)
        for index in 0..<count {
            if let hit = item(index) { candidates.append(hit) }
        }
        // Stable: equal dates keep Spotlight's order.
        let sorted = candidates.enumerated().sorted { a, b in
            let (x, y) = (a.element.modified ?? .distantPast, b.element.modified ?? .distantPast)
            return x != y ? x > y : a.offset < b.offset
        }
        return sorted.prefix(limit).map(\.element)
    }

    private static func hits(from query: NSMetadataQuery, limit: Int) -> [FileHit] {
        hits(resultCount: query.resultCount, limit: limit) { index in
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return nil }
            let url = URL(fileURLWithPath: path)
            let name = item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String ?? url.lastPathComponent
            return FileHit(
                url: url,
                displayName: name,
                contentType: item.value(forAttribute: NSMetadataItemContentTypeKey) as? String,
                modified: item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)
        }
    }
}

/// One running query plus its notification observers. Main-actor only.
@MainActor private final class QueryRun {
    let query: NSMetadataQuery
    var started = false
    /// One-shot completion for `search`; the flag is true when the result should be empty.
    var onComplete: ((Bool) -> Void)?
    private(set) var isCompleted = false
    private var observers: [any NSObjectProtocol] = []

    init(query: NSMetadataQuery) { self.query = query }

    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        })
    }

    func complete(empty: Bool) {
        guard !isCompleted else { return }
        isCompleted = true
        let handler = onComplete
        onComplete = nil
        handler?(empty)
    }

    func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }
}
