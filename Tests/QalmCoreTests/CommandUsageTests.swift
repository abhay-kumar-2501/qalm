import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct CommandUsageTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    func record(_ id: String, count: Int, age: TimeInterval, pinned: Bool = false) -> CommandUsageRecord {
        CommandUsageRecord(id: id, title: id, count: count, lastUsed: ago(age), pinned: pinned)
    }

    @Test func recencyFactorSteps() {
        #expect(Frecency.recencyFactor(lastUsed: ago(3600), now: now) == 1)
        #expect(Frecency.recencyFactor(lastUsed: ago(86_400), now: now) == 1)
        #expect(Frecency.recencyFactor(lastUsed: ago(3 * 86_400), now: now) == 0.5)
        #expect(Frecency.recencyFactor(lastUsed: ago(30 * 86_400), now: now) == 0.25)
    }

    @Test func boostFormula() {
        #expect(Frecency.boost(count: 0, lastUsed: now, now: now) == 0)
        #expect(abs(Frecency.boost(count: 1, lastUsed: now, now: now) - 0.02) < 1e-9)
        #expect(abs(Frecency.boost(count: 3, lastUsed: now, now: now) - 0.04) < 1e-9)
        #expect(abs(Frecency.boost(count: 15, lastUsed: now, now: now) - 0.08) < 1e-9)
        #expect(Frecency.boost(count: 1000, lastUsed: now, now: now) == 0.08)
        #expect(abs(Frecency.boost(count: 3, lastUsed: ago(3 * 86_400), now: now) - 0.02) < 1e-9)
        #expect(abs(Frecency.boost(count: 15, lastUsed: ago(30 * 86_400), now: now) - 0.02) < 1e-9)
    }

    @Test func applyBoostsBelowTheCeilingOnly() {
        let records = Dictionary(uniqueKeysWithValues: [
            record("launcher.apps:a", count: 3, age: 60), record("launcher.apps:exact", count: 100, age: 60),
            record("launcher.apps:near", count: 100, age: 60),
        ].map { ($0.id, $0) })
        let items = [cmd("launcher.apps:a", 0.5), cmd("launcher.apps:exact", 0.96), cmd("launcher.apps:near", 0.94),
                     cmd("launcher.apps:unknown", 0.3)]
        let boosted = Frecency.apply(to: items, records: records, now: now)
        #expect(abs(boosted[0].score - 0.54) < 1e-9)
        #expect(boosted[1].score == 0.96)
        #expect(boosted[2].score < Frecency.boostCeiling)
        #expect(boosted[2].score > 0.94)
        #expect(boosted[3].score == 0.3)
    }

    @Test func answersAndFallbacksAreNeverBoosted() {
        let records = Dictionary(uniqueKeysWithValues: [
            record("launcher.calculator:1", count: 50, age: 1), record("claude.ask:q", count: 50, age: 1),
        ].map { ($0.id, $0) })
        let items = [cmd("launcher.calculator:1", 0.5), cmd("claude.ask:q", 0.1, fallback: true)]
        let boosted = Frecency.apply(to: items, records: records, now: now)
        #expect(boosted.map(\.score) == [0.5, 0.1])
        #expect(!Frecency.isRecordable(items[0]))
        #expect(!Frecency.isRecordable(items[1]))
        #expect(Frecency.isRecordable(cmd("launcher.apps:a", 0.5)))
    }

    @Test func recordingCountsAndRefreshes() {
        var records = Frecency.recording(cmd("launcher.apps:a", 0.5, title: "Old", icon: .symbol("star")), at: ago(100), into: [])
        records = Frecency.recording(cmd("launcher.apps:a", 0.5, title: "New", subtitle: "sub",
                                         icon: .fileIcon(URL(fileURLWithPath: "/Applications/Safari.app"))), at: now, into: records)
        #expect(records.count == 1)
        #expect(records[0].count == 2)
        #expect(records[0].title == "New")
        #expect(records[0].subtitle == "sub")
        #expect(records[0].lastUsed == now)
        #expect(records[0].iconPath == "/Applications/Safari.app")
        #expect(records[0].symbol == nil)
        if case .fileIcon = records[0].icon {} else { Issue.record("expected a file icon") }
    }

    @Test func recordingKeepsAtMost300DroppingLeastRecentUnpinned() {
        var records = (0..<300).map { record("p:\($0)", count: 1, age: TimeInterval(1000 - $0)) }
        records[0].pinned = true          // the oldest, but pinned
        let updated = Frecency.recording(cmd("p:new", 0.5), at: now, into: records)
        #expect(updated.count == Frecency.capacity)
        #expect(updated.contains { $0.id == "p:0" })      // pinned survives
        #expect(!updated.contains { $0.id == "p:1" })     // oldest unpinned goes
        #expect(updated.contains { $0.id == "p:new" })
    }

    @Test func suggestionsOrderPinnedThenBoostThenRecency() {
        let records = [
            record("a", count: 1, age: 60),
            record("b", count: 15, age: 60),
            record("c", count: 15, age: 30 * 86_400),
            record("d", count: 1, age: 10, pinned: true),
            record("e", count: 1, age: 30),
            record("f", count: 3, age: 60),
        ]
        let ids = Frecency.suggestions(from: records, now: now).map(\.id)
        #expect(ids == ["d", "b", "f", "e", "a"])
        #expect(Frecency.suggestions(from: records, now: now, limit: 2).map(\.id) == ["d", "b"])
    }

    @Test func settingsStoreRoundTrip() {
        let settings = tempSettings()
        let store = SettingsCommandUsageStore(settings: settings)
        store.recordRun(of: cmd("launcher.apps:a", 0.5), at: now)
        store.recordRun(of: cmd("launcher.apps:a", 0.5), at: now)
        store.recordRun(of: cmd("launcher.calculator:x", 0.5), at: now)   // answers are not kept
        #expect(store.records.map(\.id) == ["launcher.apps:a"])
        #expect(store.records[0].count == 2)
        store.setPinned(true, id: "launcher.apps:a")
        store.setPinned(true, id: "never.ran")
        #expect(store.records.map(\.pinned) == [true])
        #expect(settings.get(.launcherUsage).count == 1)
        store.remove(id: "launcher.apps:a")
        #expect(store.records.isEmpty)
        store.recordRun(of: cmd("launcher.apps:b", 0.5), at: now)
        store.reset()
        #expect(settings.get(.launcherUsage).isEmpty)
    }
}
