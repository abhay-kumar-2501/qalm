import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct AutopilotSettingsMigrationTests {
    let directory = makeTempDirectory()
    var fileURL: URL { directory.appendingPathComponent("settings.json") }

    private func store(_ json: String) throws -> SettingsStore {
        try json.write(to: fileURL, atomically: true, encoding: .utf8)
        return SettingsStore(fileURL: fileURL)
    }

    @Test func oldBudgetKeysMoveToTheNewOnesAndAreRemoved() throws {
        let store = try store(#"{"autopilot.budget.activeMinutes": 10, "autopilot.budget.costUSD": 1.25}"#)
        AutopilotSettingsMigration.run(on: store)
        #expect(store.get(.autopilotActiveSeconds) == 600)
        #expect(store.get(.autopilotTaskUSD) == 1.25)
        #expect(store.rawValue("autopilot.budget.activeMinutes") == nil && store.rawValue("autopilot.budget.costUSD") == nil)
        store.flush()
        let reloaded = SettingsStore(fileURL: fileURL)
        #expect(reloaded.get(.autopilotActiveSeconds) == 600 && reloaded.rawValue("autopilot.budget.costUSD") == nil)
    }

    @Test func aValueAlreadyUnderTheNewKeyWinsAndOutOfRangeValuesAreClamped() throws {
        let store = try store(#"{"autopilot.budget.activeMinutes": 10, "autopilot.budget.activeSeconds": 120, "autopilot.budget.costUSD": 500}"#)
        AutopilotSettingsMigration.run(on: store)
        #expect(store.get(.autopilotActiveSeconds) == 120)
        #expect(store.get(.autopilotTaskUSD) == AutopilotSettingRanges.taskUSD.upperBound)
        #expect(store.rawValue("autopilot.budget.activeMinutes") == nil)
    }

    @Test func anOldFormatPriceTableIsRemovedAndANewOneKept() throws {
        let old = try store(#"{"autopilot.priceTable": [{"model": "m", "inputPerMTok": 1, "outputPerMTok": 2}]}"#)
        AutopilotSettingsMigration.run(on: old)
        #expect(old.rawValue("autopilot.priceTable") == nil)
        #expect(old.get(.autopilotPriceTable) == .defaults)
        #expect(old.unexpectedTypeLogCount == 0)

        let custom = AutopilotPriceTable(rows: [AutopilotModelPrice(model: "m", inputPerMTok: 1, outputPerMTok: 2)])
        let new = SettingsStore(fileURL: directory.appendingPathComponent("other.json"))
        new.set(.autopilotPriceTable, custom)
        AutopilotSettingsMigration.run(on: new)
        #expect(new.get(.autopilotPriceTable) == custom)
    }

    @Test func nothingStoredMeansNothingHappens() {
        let store = SettingsStore(fileURL: fileURL)
        AutopilotSettingsMigration.run(on: store)
        #expect(!store.hasPendingWrite)
    }

    @Test func aBadValueIsReportedOncePerKey() throws {
        let store = try store(#"{"x.count": "oops", "x.other": [1]}"#)
        let count = SettingKey("x.count", default: 3)
        for _ in 0..<5 { #expect(store.get(count) == 3) }
        #expect(store.unexpectedTypeLogCount == 1)
        #expect(store.get(SettingKey("x.other", default: "d")) == "d")
        #expect(store.unexpectedTypeLogCount == 2)
        store.set(count, 7)                                   // fixed, then broken again: reported again
        #expect(store.get(count) == 7)
    }
}
