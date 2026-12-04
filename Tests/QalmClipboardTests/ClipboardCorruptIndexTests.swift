import Foundation
import Testing
@testable import QalmClipboard

/// A damaged index must never cost the user the history it still describes, or its files.
@MainActor @Suite struct ClipboardCorruptIndexTests {
    private func names(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @Test func oneMalformedItemKeepsTheOthersAndEveryFile() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("first note"), source: nil)
        rig.store.add(text("second note"), source: nil)
        rig.store.add(text("third note"), source: nil)
        let indexURL = rig.directory.appendingPathComponent("index.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [String: Any])
        var items = try #require(object["items"] as? [[String: Any]])
        items[1].removeValue(forKey: "hash")          // one entry no longer decodes
        object["items"] = items
        try JSONSerialization.data(withJSONObject: object).write(to: indexURL)
        let filesBefore = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        #expect(filesBefore.count == 3)

        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.count == 2)
        #expect(Set(reopened.items.map(\.preview)) == ["first note", "third note"])
        // Every item file is still there, including the skipped entry's, and a copy of the damaged index.
        #expect(names(rig.directory).filter { !$0.hasPrefix("index.json") } == filesBefore)
        #expect(names(rig.directory).contains { $0.hasPrefix("index.json.corrupt-") })
        // A second launch keeps the same two and still does not delete the copy.
        let again = ClipboardStore(directory: rig.directory)
        again.load()
        #expect(again.items.count == 2)
        #expect(names(rig.directory).contains { $0.hasPrefix("index.json.corrupt-") })
    }

    @Test func anUnreadableIndexIsMovedAsideAndNoFileIsRemoved() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("keep me"), source: nil)
        let indexURL = rig.directory.appendingPathComponent("index.json")
        try Data("not json at all".utf8).write(to: indexURL)
        let blobs = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        #expect(blobs.count == 1)

        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.isEmpty)
        #expect(names(rig.directory).filter { !$0.hasPrefix("index.json") } == blobs)
        let aside = try #require(names(rig.directory).first { $0.hasPrefix("index.json.corrupt-") })
        #expect(try String(contentsOf: rig.directory.appendingPathComponent(aside), encoding: .utf8) == "not json at all")
        #expect(!FileManager.default.fileExists(atPath: indexURL.path))
    }

    @Test func noItemFileIsDeletedOnLaterLaunchesAfterTheDamage() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("one"), source: nil)
        rig.store.add(text("two"), source: nil)
        let blobs = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        try Data("garbage".utf8).write(to: rig.directory.appendingPathComponent("index.json"))
        for _ in 0..<2 {                         // two launches after the damage
            let launch = ClipboardStore(directory: rig.directory)
            launch.load()
            launch.add(text("new \(UUID().uuidString)"), source: nil)   // the index is rewritten
        }
        let after = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        #expect(Set(blobs).isSubset(of: Set(after)))
        #expect(names(rig.directory).contains { $0.hasPrefix("index.json.corrupt-") })
    }

    // MARK: Copies of the damaged index

    private func corruptNames(_ directory: URL) -> [String] { names(directory).filter { $0.hasPrefix("index.json.corrupt-") } }

    @Test func atMostTwoCopiesAreKept() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("x"), source: nil)
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<3 {
            try Data("garbage".utf8).write(to: rig.directory.appendingPathComponent("index.json"))
            let store = ClipboardStore(directory: rig.directory, clock: { now })
            store.load()
            store.add(text("n \(UUID().uuidString)"), source: nil)
            now.addTimeInterval(60)
        }
        #expect(corruptNames(rig.directory).count == 2)
    }

    @Test func copiesExpireAfterAWeekAndThenTheSweepWorksAgain() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("old"), source: nil)
        let blobs = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        try Data("garbage".utf8).write(to: rig.directory.appendingPathComponent("index.json"))
        let first = ClipboardStore(directory: rig.directory, clock: { now })
        first.load()
        #expect(first.indexWasUnreadable)
        now.addTimeInterval(6 * 86_400)
        ClipboardStore(directory: rig.directory, clock: { now }).load()
        #expect(corruptNames(rig.directory).count == 1)
        #expect(Set(blobs).isSubset(of: Set(names(rig.directory))))
        now.addTimeInterval(2 * 86_400)                       // now 8 days old
        let later = ClipboardStore(directory: rig.directory, clock: { now })
        later.load()
        #expect(corruptNames(rig.directory).isEmpty && !later.indexWasUnreadable)
        #expect(names(rig.directory).filter { !$0.hasPrefix("index.json") }.isEmpty)   // the sweep ran
    }

    @Test func clearHistoryRemovesTheCopiesAndTheFilesOnlyTheyReferenced() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("lost to the damage"), source: nil)
        try Data("garbage".utf8).write(to: rig.directory.appendingPathComponent("index.json"))
        let store = ClipboardStore(directory: rig.directory)
        store.load()
        let pinned = try #require(store.add(text("pinned after"), source: nil))
        store.setPinned(id: pinned.id, true)
        store.add(text("unpinned after"), source: nil)
        store.clearUnpinned()
        #expect(corruptNames(rig.directory).isEmpty)
        let files = names(rig.directory).filter { !$0.hasPrefix("index.json") }
        #expect(files == [pinned.blob])
    }

    @Test func aSecretsFilesAreDeletedAtLoadEvenWithACopyKeepingTheSweepOff() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = try #require(rig.store.add(text("harmless"), source: nil))
        let indexURL = rig.directory.appendingPathComponent("index.json")
        let good = try Data(contentsOf: indexURL)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try Data("garbage".utf8).write(to: indexURL)
        ClipboardStore(directory: rig.directory, clock: { now }).load()          // makes a copy: sweep is off
        #expect(!corruptNames(rig.directory).isEmpty)
        // The old index comes back, now with a preview that looks like a token.
        var object = try #require(JSONSerialization.jsonObject(with: good) as? [String: Any])
        var items = try #require(object["items"] as? [[String: Any]])
        items[0]["preview"] = "ghp_aB3dE5gH7jK9mN1pQ3sT5vW7yZ2bC4eF6hJ8"
        object["items"] = items
        try JSONSerialization.data(withJSONObject: object).write(to: indexURL)
        let store = ClipboardStore(directory: rig.directory, clock: { now })
        store.load()
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(item.blob).path))
    }

    @Test func theFeatureSaysOnceWhenHistoryCouldNotBeRead() {
        #expect(ClipboardFeature.unreadableIndexMessage == "Clipboard history couldn't be read; older items were set aside.")
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(!rig.store.indexWasUnreadable)
    }
}
