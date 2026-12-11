import Foundation
import Testing
@testable import QalmCore

/// Stands in for the file write: records the thread and the content of every write, and can fail.
private final class WriteRecorder: @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var _written: [Int] = []
    private var _onMain = 0
    var failing = false
    var written: [Int] { lock.withLock { _written } }
    var onMain: Int { lock.withLock { _onMain } }

    func write(_ data: Data, _ url: URL) throws {
        lock.withLock { if Thread.isMainThread { _onMain += 1 } }
        if lock.withLock({ failing }) { throw Failure() }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        lock.withLock { _written.append(object?["a.n"] as? Int ?? -1) }
        try data.write(to: url, options: .atomic)
    }
}

@MainActor @Suite struct SettingsStoreWriteTests {
    let directory = makeTempDirectory()
    var fileURL: URL { directory.appendingPathComponent("settings.json") }
    let key = SettingKey("a.n", default: 0)

    private func store(_ recorder: WriteRecorder) -> SettingsStore {
        SettingsStore(fileURL: fileURL, debounce: .zero, writeFile: { try recorder.write($0, $1) })
    }

    @Test func debouncedWritesRunOffMainAndStayInOrder() async {
        let recorder = WriteRecorder()
        let store = store(recorder)
        for n in 1...20 {
            store.set(key, n)
            await store.waitForPendingWrite()
        }
        #expect(recorder.written == Array(1...20))
        #expect(recorder.onMain == 0)
        #expect(SettingsStore(fileURL: fileURL).get(key) == 20)
    }

    @Test func flushWritesBeforeItReturnsAndAfterEarlierSaves() async {
        let recorder = WriteRecorder()
        let store = store(recorder)
        store.set(key, 1)
        await store.waitForPendingWrite()
        #expect(recorder.onMain == 0)               // a normal, debounced save is never on main
        store.set(key, 2)
        store.flush()                               // the quit path: the file is final when this returns
        #expect(recorder.written == [1, 2])         // (the flush itself writes on the calling thread)
        #expect(SettingsStore(fileURL: fileURL).get(key) == 2)
    }

    @Test func aFailedBackgroundWriteIsReportedOnceOnMain() async {
        let recorder = WriteRecorder()
        recorder.failing = true
        let store = store(recorder)
        var reports = 0
        store.onSaveFailure = { reports += 1 }
        store.set(key, 1)
        await store.waitForPendingWrite()
        store.set(key, 2)
        await store.waitForPendingWrite()
        #expect(reports == 1)
        #expect(recorder.onMain == 0)
    }

    @Test func discardingEverythingCancelsThePendingWrite() async {
        let recorder = WriteRecorder()
        let store = store(recorder)
        store.set(key, 1)
        store.discardAllWithoutSaving()
        store.flush()
        await store.waitForPendingWrite()
        #expect(recorder.written.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func quiescingBeforeRemovingTheFolderLeavesNothingToWriteBack() async {
        let recorder = WriteRecorder()
        let store = store(recorder)
        store.set(key, 1)
        store.quiesce()                              // the pending change is written now
        #expect(recorder.written == [1])
        try? FileManager.default.removeItem(at: directory)
        store.discardAllWithoutSaving()
        await store.waitForPendingWrite()
        store.flush()
        #expect(recorder.written == [1])             // nothing came after the removal
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }
}
