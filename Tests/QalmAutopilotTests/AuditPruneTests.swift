import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// Sets the modification date of a task folder and of its `log.jsonl`.
func age(_ folder: URL, to date: Date) throws {
    let fm = FileManager.default
    let log = folder.appendingPathComponent("log.jsonl")
    if fm.fileExists(atPath: log.path) { try fm.setAttributes([.modificationDate: date], ofItemAtPath: log.path) }
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
}

/// Audit-log retention (10A.5: 30 days or 200 MB by default, editable): old logs go to the
/// Trash through the injected trash, never deleted; a live task's folder is never touched.
@Suite struct AuditPruneTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 3600

    /// Lives as long as the test: its deinit removes the folder, and the fake Trash is inside it.
    private let tempDir = TempDir()

    private func make() -> (TempDir, URL, AuditStore) {
        let dir = tempDir
        let root = dir.folder("tasks")
        return (dir, root, AuditStore(root: root, remove: fakeTrash(dir)))
    }

    private func task(_ store: AuditStore, _ root: URL, daysAgo: Double, bytes: Int = 0, from now: Date) throws -> String {
        let id = TaskID()
        store.log(for: id).write("instruction", ["instruction": "x"])
        let folder = root.appendingPathComponent(id.rawValue)
        if bytes > 0 { try Data(count: bytes).write(to: folder.appendingPathComponent("screenshot-01.jpg")) }
        try age(folder, to: now.addingTimeInterval(-daysAgo * day))
        return id.rawValue
    }

    private func trashed(_ dir: TempDir) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.folder(".Trash-test").path)) ?? []
        return items.map { String($0.split(separator: "-", maxSplits: 5).last ?? "") }
    }

    @Test func logsOlderThanTheRetentionGoToTheTrash() throws {
        let (dir, root, store) = make()
        let old = try task(store, root, daysAgo: 12, from: now)
        let recent = try task(store, root, daysAgo: 5, from: now)
        let result = store.prune(now: now, retention: AuditStore.Retention(days: 10, megabytes: 200))
        #expect(result == [old])
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [recent])
        #expect(trashed(dir).count == 1)                                  // in the Trash, not deleted
    }

    @Test func theOldestGoFirstUntilTheFolderFitsTheSizeLimit() throws {
        let (_, root, store) = make()
        let mb = 1024 * 1024
        let oldest = try task(store, root, daysAgo: 3, bytes: mb, from: now)
        let middle = try task(store, root, daysAgo: 2, bytes: mb, from: now)
        let newest = try task(store, root, daysAgo: 1, bytes: mb, from: now)
        let result = store.prune(now: now, retention: AuditStore.Retention(maxAge: 30 * day, maxBytes: Int64(2 * mb + mb / 2)))
        #expect(result == [oldest])
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [middle, newest])
    }

    @Test func aLiveTaskIsNeverPrunedHoweverOld() throws {
        let (_, root, store) = make()
        let kept = try task(store, root, daysAgo: 90, from: now)
        let live = try task(store, root, daysAgo: 90, from: now)
        let old = try task(store, root, daysAgo: 90, from: now)
        let result = store.prune(now: now, keep: [kept], retention: AuditStore.Retention(days: 1, megabytes: 20),
                                 isLive: { $0 == live })
        #expect(result == [old])
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [kept, live])
    }

    @Test func aSkippedLogStillCountsAsGoneSoNewerOnesAreNotTrashedInItsPlace() throws {
        let (_, root, store) = make()
        let mb = 1024 * 1024
        let live = try task(store, root, daysAgo: 3, bytes: mb, from: now)
        let middle = try task(store, root, daysAgo: 2, bytes: mb, from: now)
        let newest = try task(store, root, daysAgo: 1, bytes: mb, from: now)
        let limit = AuditStore.Retention(maxAge: 30 * day, maxBytes: Int64(2 * mb + mb / 2))
        #expect(store.prune(now: now, retention: limit, isLive: { $0 == live }).isEmpty)
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [live, middle, newest])

        // The same when the Trash refuses the oldest one.
        struct Refused: Error {}
        let refusing = AuditStore(root: root, remove: { _ in throw Refused() })
        #expect(refusing.prune(now: now, retention: limit).isEmpty)
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [live, middle, newest])
    }

    @Test func markingATaskInterruptedKeepsItsModificationDates() throws {
        let (_, root, store) = make()
        let id = try task(store, root, daysAgo: 25, from: now)
        let folder = root.appendingPathComponent(id)
        let aged = now.addingTimeInterval(-25 * day)
        #expect(store.markUnfinishedAsInterrupted(now: now) == [id])
        for url in [folder, folder.appendingPathComponent("log.jsonl")] {
            let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            #expect(date == aged)
        }
        // A crashed task has no fresh retention window: it still ages out on schedule.
        #expect(store.prune(now: now, retention: AuditStore.Retention(days: 20, megabytes: 200)) == [id])
    }

    @Test func aLogWrittenRecentlyCountsAsRecentEvenInAnOldFolder() throws {
        let (_, root, store) = make()
        let id = try task(store, root, daysAgo: 40, from: now)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-day)],
                                              ofItemAtPath: root.appendingPathComponent(id).appendingPathComponent("log.jsonl").path)
        #expect(store.prune(now: now, retention: AuditStore.Retention(days: 30, megabytes: 200)).isEmpty)
    }

    @Test func retentionComesFromTheSettingsKeysAndIsClamped() {
        #expect(AuditStore.Retention(days: 30, megabytes: 200) == AuditStore.Retention())
        #expect(AuditStore.Retention(days: 0, megabytes: 0).maxAge == day)
    }
}

/// The engine runs the housekeeping off the main actor, at start and after each task.
@MainActor @Suite(.timeLimit(.minutes(5))) struct EngineHousekeepingTests {
    @Test func startMarksInterruptedAndPrunesWithTheSettingsRetention() async throws {
        let h = Harness(model: TestModel([]))
        let root = h.dir.url.appendingPathComponent("tasks")
        let store = AuditStore(root: root, remove: { _ in })
        let old = TaskID(), unfinished = TaskID()
        store.log(for: old).write("finished", ["outcome": "succeeded"])
        store.log(for: unfinished).write("instruction", ["instruction": "x"])
        try age(root.appendingPathComponent(old.rawValue), to: Date().addingTimeInterval(-3 * 24 * 3600))
        h.settings.set(.autopilotLogRetentionDays, 2)
        let trashed = await h.engine.startHousekeeping().value
        #expect(trashed == [old.rawValue])
        #expect(store.log(for: unfinished).records().last?["outcome"]?.stringValue == "interrupted")
    }

    @Test func aFinishedTaskTriggersPruningButTheRunningOneIsSafe() async throws {
        let trash = FakeTool("files_trash", effect: .destructive)
        let h = Harness(model: TestModel([Turns.plan(effects: [.destructive]), Turns.call("files_trash"), Turns.finish()]), tools: [trash])
        let root = h.dir.url.appendingPathComponent("tasks")
        let store = AuditStore(root: root, remove: { _ in })
        let longAgo = Date().addingTimeInterval(-40 * 24 * 3600)
        let old = TaskID()
        store.log(for: old).write("finished", ["outcome": "succeeded"])
        try age(root.appendingPathComponent(old.rawValue), to: longAgo)

        let id = await h.startApproved()
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        try age(root.appendingPathComponent(id.rawValue), to: longAgo)     // even an old-looking running task is safe
        #expect(h.engine.liveTasks.contains(id.rawValue))
        #expect(await h.engine.pruneLogs().value == [old.rawValue])

        let older = TaskID()
        store.log(for: older).write("finished", ["outcome": "succeeded"])
        try age(root.appendingPathComponent(older.rawValue), to: longAgo)
        h.engine.answer(.approve, for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(!h.engine.liveTasks.contains(id.rawValue))
        let pruning = try #require(h.engine.lastPruning, "the task's end starts a pruning")
        #expect(await pruning.value.contains(older.rawValue))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(older.rawValue).path))
    }
}
