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
}
