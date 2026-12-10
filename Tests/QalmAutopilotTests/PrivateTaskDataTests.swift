import Darwin
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

private func mode(_ url: URL) -> Int {
    var info = stat()
    return lstat(url.path, &info) == 0 ? Int(info.st_mode & 0o777) : -1
}

private func hasBackupExclusion(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) > 0
}

/// M1 stopgap: task folders are 0700, their files 0600, and the tasks root and each task folder
/// are kept out of backups.
@Suite struct TaskFolderModeTests {
    @Test func aFreshTaskFolderIsOwnerOnlyAndExcludedFromBackup() throws {
        let dir = TempDir()
        let root = dir.url.appendingPathComponent("Autopilot/tasks")
        let store = AuditStore(root: root)
        let id = TaskID()
        store.log(for: id).write("instruction", ["instruction": "x"])
        store.saveTask(CheckpointDurabilityTests().file(id, state: .running))
        store.saveBlackboard(Blackboard(), for: id)
        store.writeIntent(.cleared, for: id)
        store.appendConversation([.object(["type": "start"])], for: id, step: 1)
        UndoJournal(fileURL: store.journalURL(for: id)).record(.created(dir.url.appendingPathComponent("x")))

        let folder = store.directory(for: id)
        #expect(mode(root) == 0o700)
        #expect(mode(folder) == 0o700)
        #expect(mode(folder.appendingPathComponent("steps")) == 0o700)
        #expect(mode(folder.appendingPathComponent("steps/1")) == 0o700)
        for name in ["log.jsonl", "task.json", "blackboard.json", "intent.json", "journal.jsonl", "steps/1/conversation.jsonl"] {
            #expect(mode(folder.appendingPathComponent(name)) == 0o600, "\(name)")
        }
        #expect(hasBackupExclusion(root))
        #expect(hasBackupExclusion(folder))
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func aLooseExistingFolderIsTightenedWhenOpened() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let store = AuditStore(root: root)
        let id = TaskID()
        let folder = store.directory(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: Int16(0o755))])
        chmod(root.path, 0o755)
        store.saveTask(CheckpointDurabilityTests().file(id, state: .running))
        _ = store.log(for: id)
        #expect(mode(folder) == 0o700)
        #expect(mode(root) == 0o700)
    }

    @Test func aSymlinkedLogIsNeverChmoddedOrWrittenThrough() throws {
        let dir = TempDir()
        let target = dir.file("elsewhere/target.txt", "keep")
        chmod(target.path, 0o644)
        let folder = dir.folder("tasks/\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("log.jsonl"), withDestinationURL: target)
        let log = AuditLog(directory: folder)
        log.write("instruction", ["instruction": "x"])
        #expect(mode(target) == 0o644)
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep")

        // A symlinked task folder: nothing is written through it either.
        let outside = dir.folder("outside")
        chmod(outside.path, 0o755)
        let linked = dir.url.appendingPathComponent("tasks/\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        AuditLog(directory: linked).write("instruction", ["instruction": "x"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(mode(outside) == 0o755)

        // A loose log.jsonl behind a symlinked task folder is not tightened through the link.
        let behind = dir.file("outside/log.jsonl", "")
        chmod(behind.path, 0o644)
        _ = AuditLog(directory: linked)
        #expect(mode(behind) == 0o644)
    }

    @Test func aLooseExistingLogIsTightenedOnOpen() throws {
        let dir = TempDir()
        let log = dir.file("task/log.jsonl", "")
        chmod(log.path, 0o644)
        _ = AuditLog(directory: log.deletingLastPathComponent())
        #expect(mode(log) == 0o600)
    }

    @Test func atomicWritesNeverFollowALinkAndAreOwnerOnly() throws {
        let dir = TempDir()
        let target = dir.file("elsewhere/target.txt", "keep")
        let url = dir.url.appendingPathComponent("task/task.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: AtomicFile.partialURL(for: url), withDestinationURL: target)
        #expect(throws: (any Error).self) { try AtomicFile.write(Data("new".utf8), to: url) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep")

        let journal = dir.url.appendingPathComponent("task/journal.jsonl")
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: target)
        AtomicFile.append(Data("line\n".utf8), to: journal)
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep")

        let plain = dir.url.appendingPathComponent("task/blackboard.json")
        try AtomicFile.write(Data("{}".utf8), to: plain)
        #expect(mode(plain) == 0o600)
    }

    @Test func aSymlinkIsNeverTakenForAPrivateFolder() throws {
        let dir = TempDir()
        let target = dir.folder("elsewhere")
        chmod(target.path, 0o755)
        let link = dir.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: (any Error).self) { try FileManager.default.ensurePrivateDirectory(at: link) }
        #expect(mode(target) == 0o755)
    }
}

/// M4 stopgap: screenshots are written only with screenshot evidence on.
@Suite(.timeLimit(.minutes(5))) struct ScreenshotEvidenceTests {
    @Test func offByDefaultNothingIsWritten() throws {
        let dir = TempDir()
        let store = AuditStore(root: dir.folder("tasks"))
        let id = TaskID()
        let log = store.log(for: id)
        log.write("instruction")
        let name = log.saveScreenshot(Data([0xFF, 0xD8]), index: 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory(for: id).path)
        #expect(!files.contains { $0.hasSuffix(".jpg") })
        #expect(name == nil)
        #expect(SettingKey<Bool>.autopilotSaveScreenshotEvidence.defaultValue == false)
    }

    @Test func onTheScreenshotIsWrittenOwnerOnly() throws {
        let dir = TempDir()
        let store = AuditStore(root: dir.folder("tasks"))
        let id = TaskID()
        let name = try #require(store.log(for: id, savesScreenshots: true).saveScreenshot(Data([0xFF, 0xD8]), index: 1))
        let file = store.directory(for: id).appendingPathComponent(name)
        #expect(try Data(contentsOf: file) == Data([0xFF, 0xD8]))
        #expect(mode(file) == 0o600)
    }

    @MainActor @Test func theEngineFollowsTheSetting() {
        let h = Harness(model: TestModel([]))
        #expect(h.engine.savesScreenshots == false)
        h.settings.set(.autopilotSaveScreenshotEvidence, true)
        #expect(h.engine.savesScreenshots == true)
    }
}

/// M2: expired logs are really deleted, only task-named folders directly in the tasks root.
@Suite struct TaskFolderRemovalTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func expiredLogsAreGoneAndNothingReachesTheTrash() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let trash = dir.folder(".Trash-test")
        let store = AuditStore(root: root)                          // the real removal
        let old = TaskID(), recent = TaskID()
        for id in [old, recent] { store.log(for: id).write("instruction") }
        try age(root.appendingPathComponent(old.rawValue), to: now.addingTimeInterval(-40 * 24 * 3600))
        try age(root.appendingPathComponent(recent.rawValue), to: now.addingTimeInterval(-1 * 24 * 3600))
        let notes = dir.folder("tasks/notes")                       // not a task folder
        try age(notes, to: now.addingTimeInterval(-90 * 24 * 3600))

        #expect(store.prune(now: now) == [old.rawValue])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(old.rawValue).path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(recent.rawValue).path))
        #expect(FileManager.default.fileExists(atPath: notes.path), "a non-task folder is left alone")
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    /// A folder whose journal holds an Undo backup (`.modifiedFile`) is never evicted for size, and
    /// when it expires it goes to the Trash, not away for good.
    @Test func anUndoBackupSurvivesSizeEvictionAndExpiresToTheTrash() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let trashed = Mutex<[String]>([])
        let store = AuditStore(root: root, trash: { url in trashed.withLock { $0.append(url.lastPathComponent) }; try fakeTrash(dir)(url) })
        let mb = 1024 * 1024
        func task(daysAgo: Double, backup: Bool) throws -> String {
            let id = TaskID()
            store.log(for: id).write("instruction")
            let folder = root.appendingPathComponent(id.rawValue)
            try Data(count: mb).write(to: folder.appendingPathComponent("blob"))
            if backup {
                let copy = folder.appendingPathComponent("backups/1-notes.txt")
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("old text".utf8).write(to: copy)
                UndoJournal(fileURL: store.journalURL(for: id)).record(.modifiedFile(original: dir.url.appendingPathComponent("notes.txt"), backup: copy))
            }
            try age(folder, to: now.addingTimeInterval(-daysAgo * 24 * 3600))
            return id.rawValue
        }
        let oldWithBackup = try task(daysAgo: 3, backup: true)
        let middle = try task(daysAgo: 2, backup: false)
        let newest = try task(daysAgo: 1, backup: false)
        // The backup's own size does not count: the other two (2 MB) fit under 2.5 MB.
        let roomy = AuditStore.Retention(maxAge: 30 * 24 * 3600, maxBytes: Int64(2 * mb + mb / 2))
        #expect(store.prune(now: now, retention: roomy).isEmpty)
        let sized = AuditStore.Retention(maxAge: 30 * 24 * 3600, maxBytes: Int64(mb + mb / 2))
        #expect(store.prune(now: now, retention: sized) == [middle])
        #expect(Set(store.taskDirectories().map(\.lastPathComponent)) == [oldWithBackup, newest])
        #expect(trashed.withLock { $0 }.isEmpty)

        // Expired: the backup folder goes to the Trash, the other is deleted.
        let expired = AuditStore.Retention(maxAge: 12 * 3600, maxBytes: Int64(100 * mb))
        #expect(Set(store.prune(now: now, retention: expired)) == [oldWithBackup, newest])
        #expect(trashed.withLock { $0 } == [oldWithBackup])
        #expect(store.taskDirectories().isEmpty)
        let inTrash = try FileManager.default.contentsOfDirectory(atPath: dir.folder(".Trash-test").path)
        #expect(inTrash.count == 1 && inTrash[0].hasSuffix(oldWithBackup))
    }

    @Test func aSymlinkedTaskEntryIsUnlinkedNotFollowed() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let outside = dir.folder("Outside")
        let kept = dir.file("Outside/keep.txt", "keep")
        let link = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try TaskFolderRemoval.remove(link, root: root)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func anythingButATaskFolderDirectlyInTheRootIsRefused() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let sibling = dir.folder(UUID().uuidString)                         // task-named, outside the root
        let nested = dir.folder("tasks/\(UUID().uuidString)/\(UUID().uuidString)")
        let named = dir.folder("tasks/notes")
        let file = dir.file("tasks/\(UUID().uuidString)")
        let escaping = root.appendingPathComponent("x/../../\(sibling.lastPathComponent)")
        for url in [sibling, nested, named, file, escaping] {
            #expect(throws: TaskFolderRemoval.Refused.self) { try TaskFolderRemoval.remove(url, root: root) }
            #expect(FileManager.default.fileExists(atPath: url.standardizedFileURL.path), "\(url.path)")
        }
    }
}

/// L11: Undo and resume re-check every journal path against the scope.
@Suite(.timeLimit(.minutes(5))) struct UndoScopeTests {
    final class Spy: UndoPerforming {
        let seen = Mutex<[UndoEntry]>([])
        let base: FileUndoPerformer
        init(_ base: FileUndoPerformer) { self.base = base }
        func undo(_ entry: UndoEntry) async -> UndoResult {
            seen.withLock { $0.append(entry) }
            return await base.undo(entry)
        }
    }

    @Test func outOfScopeEntriesAreRefusedAndInScopeOnesUndone() async throws {
        let dir = TempDir()
        let root = dir.folder("Root")
        let outside = dir.file("Sibling/secret.txt", "secret")
        let moved = dir.file("Root/moved.txt", "m")
        let made = dir.file("Root/made.txt", "made")
        let keychain = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Keychains/login.keychain-db")
        let journal = UndoJournal(fileURL: dir.url.appendingPathComponent("task/journal.jsonl"))
        journal.record(.created(made))
        journal.record(.created(outside))
        journal.record(.created(keychain))
        journal.record(.moved(from: URL(fileURLWithPath: "/etc/qalm-planted"), to: moved))
        journal.record(.renamed(from: root.appendingPathComponent("back.txt"), to: outside))
        journal.setScope(AutopilotScope(allowedRoots: [root]))

        let spy = Spy(FileUndoPerformer(trash: fakeTrash(dir)))
        let results = await journal.undoAll(using: spy)
        #expect(spy.seen.withLock { $0 } == [.created(made)])
        #expect(results.filter { $0.text.hasPrefix("Refused") }.count == 4)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: moved.path))
        #expect(!FileManager.default.fileExists(atPath: made.path))
        #expect(journal.entries.count == 4, "refused entries stay; nothing was performed")
    }

    @Test func aMoveBackFromTheTrashIsStillUndone() async throws {
        let dir = TempDir()
        let root = dir.folder("Root")
        let original = root.appendingPathComponent("a.txt")
        let trashed = dir.file("UserTrash/a.txt", "a")
        let url = dir.url.appendingPathComponent("task/journal.jsonl")
        let journal = UndoJournal(fileURL: url)
        _ = journal.journaledTrash(original, trashDirectory: trashed.deletingLastPathComponent()) { trashed }
        // Reloaded from disk, as at a relaunch: the Trash marking survives.
        let reloaded = UndoJournal(fileURL: url)
        reloaded.setScope(AutopilotScope(allowedRoots: [root]), trashRoot: { [folder = trashed.deletingLastPathComponent()] _ in folder })
        let results = await reloaded.undoAll(using: FileUndoPerformer(trash: fakeTrash(dir)))
        #expect(results.allSatisfy { if case .undone = $0 { true } else { false } }, "\(results)")
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    /// Only the resolved Trash is exempt: a folder named like one anywhere else, or a resolver
    /// that fails, leaves both sides checked, so the move back is refused.
    @Test func aFolderNamedLikeATrashOrAFailedLookupGetsNoExemption() async throws {
        struct NoTrash: Error {}
        let realTrash: UndoJournal.TrashRootResolver = { _ in URL(fileURLWithPath: "/nonexistent/qalm-trash") }
        let failing: UndoJournal.TrashRootResolver = { _ in throw NoTrash() }
        for (folder, resolver) in [("Trash", realTrash), (".Trash", realTrash), ("MyTrash", realTrash), ("x/.Trash", UndoJournal.liveTrashRoot),
                                   ("UserTrash", failing)] {
            let dir = TempDir()
            let root = dir.folder("Root")
            let original = root.appendingPathComponent("a.txt")
            let trashed = dir.file("\(folder)/a.txt", "a")
            let journal = UndoJournal(fileURL: nil)
            _ = journal.journaledTrash(original, trashDirectory: trashed.deletingLastPathComponent()) { trashed }
            journal.setScope(AutopilotScope(allowedRoots: [root]), trashRoot: resolver)
            let results = await journal.undoAll(using: FileUndoPerformer(trash: fakeTrash(dir)))
            #expect(results.count == 1 && results[0].text.hasPrefix("Refused"), "\(folder): \(results)")
            #expect(FileManager.default.fileExists(atPath: trashed.path), "\(folder)")
            #expect(!FileManager.default.fileExists(atPath: original.path), "\(folder)")
        }
    }

    @MainActor @Test func resumeRefusesAPlantedEntryAndUndoLeavesItAlone() async throws {
        let dir = TempDir()
        let gate = Latch()
        let slow = FakeTool("files_touch", effect: .localReversible, gate: gate)
        let h = Harness(model: TestModel([Turns.plan(apps: [nil], toolsets: ["files"],
                                                     postconditions: [["kind": "fileExists", "path": "/nonexistent/x"]]),
                                          Turns.call("files_touch")]), tools: [slow], dir: dir)
        let id = await h.startApproved()
        await h.until("touching") { slow.runs == 1 }
        h.engine.interruptAll()
        gate.open()

        // Planted while qalm was not running: a creation outside the allowed roots.
        let outside = dir.file("Sibling/planted.txt", "keep")
        let store = AuditStore(root: dir.url.appendingPathComponent("tasks"))
        UndoJournal(fileURL: store.journalURL(for: id)).record(.created(outside))

        let h2 = Harness(model: TestModel([]), dir: dir)
        #expect(await h2.engine.restoreInterrupted() == [id])
        h2.engine.resumeInterrupted(id)
        let records = store.log(for: id).records()
        #expect(records.contains { $0["type"]?.stringValue == "journal_refused" })
        h2.engine.stop(id)
        await h2.until("stopped") { h2.state(id)?.isFinished == true }
        h2.engine.undo(id)
        await h2.until("undo ran") { store.log(for: id).records().contains { $0["type"]?.stringValue == "undo" } }
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(h2.snapshot(id)?.summary?.contains("Refused") == true)
    }
}
