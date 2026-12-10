import AppKit
import Foundation
import Testing
@testable import QalmCore

/// A command bar row with a no-op action, for sectioning, frecency and view tests.
func cmd(_ id: String, _ score: Double, title: String? = nil, subtitle: String? = nil, icon: CommandIcon = .none,
         fallback: Bool = false, group: CommandGroup? = nil, accessory: CommandAccessory? = nil,
         preview: CommandPreview? = nil, completion: String? = nil, control: CommandInlineControl? = nil,
         status: String? = nil, secondary: [(title: String, action: CommandAction)] = [],
         secondaryInfo: [CommandActionInfo] = []) -> CommandItem {
    CommandItem(id: id, title: title ?? id, subtitle: subtitle, icon: icon, score: score, isFallback: fallback,
                action: { _ in .keepOpen }, secondary: secondary, group: group, accessory: accessory, preview: preview,
                completion: completion, control: control, status: status, secondaryInfo: secondaryInfo)
}

/// The `12 km in mi` card of spec 3.6.
let kmCard = AnswerCard(leftValue: "12 km", leftCaption: "Kilometres", rightValue: "7.456 mi", rightCaption: "Miles",
                        footnotes: ["1 mi = 1.609 km"],
                        alternates: [CommandFact("Metres", "12,000 m"), CommandFact("Feet", "39,370 ft")])

/// Yields fixed items for every query (or per-query items from `table`).
@MainActor final class FixedProvider: CommandProvider {
    let id: String
    let feature: FeatureID = .launcher
    var items: [CommandItem]
    var table: [String: [CommandItem]] = [:]
    /// Queries this provider is still working on: it yields nothing and does not finish (a slow
    /// file search).
    var pending: Set<String> = []
    private var held: [AsyncStream<[CommandItem]>.Continuation] = []

    /// A pending query finally answers.
    func answer(_ items: [CommandItem]) {
        held.forEach { $0.yield(items); $0.finish() }
        held = []
    }
    private(set) var queries: [String] = []

    init(id: String, items: [CommandItem] = []) {
        self.id = id
        self.items = items
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        queries.append(query.text)
        let rows = table[query.text] ?? items
        if pending.contains(query.text) {
            let (stream, continuation) = AsyncStream<[CommandItem]>.makeStream()
            held.append(continuation)   // kept open: the provider never answers
            return stream
        }
        return AsyncStream { continuation in
            continuation.yield(rows)
            continuation.finish()
        }
    }
}

/// A usage store in memory.
@MainActor final class MemoryUsageStore: CommandUsageStoring {
    var records: [CommandUsageRecord] = []
    private(set) var removed: [String] = []
    func recordRun(of item: CommandItem, at date: Date) {
        guard Frecency.isRecordable(item) else { return }
        records = Frecency.recording(item, at: date, into: records)
    }
    func setPinned(_ pinned: Bool, id: String) {
        if let index = records.firstIndex(where: { $0.id == id }) { records[index].pinned = pinned }
    }
    func remove(id: String) {
        removed.append(id)
        records.removeAll { $0.id == id }
    }
    func reset() { records = [] }
}

@MainActor func tempSettings() -> SettingsStore {
    SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
}

/// A main-actor box that `@Sendable` closures may capture.
@MainActor final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Lets queued main-actor tasks (provider streams, action tasks) run.
@MainActor func drainMainActor(_ rounds: Int = 6) async {
    for _ in 0..<rounds { await Task.yield() }
}

/// Waits until `condition` holds, letting main-actor tasks run in between. `limit` is only a
/// backstop for a condition that never comes true (a hang), so it is generous for a busy CI Mac;
/// running out records an issue at the caller instead of falling through silently.
@MainActor func eventually(_ limit: Duration = .seconds(30), sourceLocation: SourceLocation = #_sourceLocation,
                           _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("Timed out waiting for the condition", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
}
