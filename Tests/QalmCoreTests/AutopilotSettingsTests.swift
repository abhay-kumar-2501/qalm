import Foundation
import Testing
@testable import QalmCore

/// The shared Autopilot keys (engine, tools and Settings pane read and write these names).
@Suite struct AutopilotSettingsTests {
    @Test func theNamesAndDefaultsAreTheContract() {
        #expect(SettingKey<Int>.autopilotToolRounds.name == "autopilot.budget.toolRounds" && SettingKey<Int>.autopilotToolRounds.defaultValue == 25)
        #expect(SettingKey<Double>.autopilotActiveSeconds.name == "autopilot.budget.activeSeconds" && SettingKey<Double>.autopilotActiveSeconds.defaultValue == 300)
        #expect(SettingKey<Double>.autopilotTaskUSD.name == "autopilot.budget.taskUSD" && SettingKey<Double>.autopilotTaskUSD.defaultValue == 0.5)
        #expect(SettingKey<Double>.autopilotDailyUSD.name == "autopilot.budget.dailyUSD" && SettingKey<Double>.autopilotDailyUSD.defaultValue == 5)
        #expect(SettingKey<AutopilotPriceTable>.autopilotPriceTable.name == "autopilot.priceTable")
        #expect(SettingKey<[String]>.autopilotAllowedRoots.name == "autopilot.allowedRoots")
        #expect(SettingKey<[String]>.autopilotAllowedRoots.defaultValue == ["~/Desktop", "~/Documents", "~/Downloads"])
        #expect(SettingKey<[String]>.autopilotDeniedAppOverrides.name == "autopilot.deniedAppOverrides")
        #expect(SettingKey<[String: AutopilotAppAccessLevel]>.autopilotAppAccess.name == "autopilot.appAccess")
        #expect(SettingKey<[AutopilotPlace]>.autopilotPlaces.name == "autopilot.places")
        #expect(SettingKey<Bool>.autopilotNeverSendScreenshots.name == "autopilot.neverSendScreenshots")
        #expect(SettingKey<Bool>.autopilotSkipPlanCard.name == "autopilot.skipPlanCard")
        #expect(SettingKey<Bool>.autopilotContactsEnabled.name == "autopilot.contacts.enabled")
        #expect(SettingKey<Bool>.autopilotOpenMailDrafts.name == "autopilot.mail.openDrafts")
        #expect(SettingKey<Int>.autopilotLogRetentionDays.name == "autopilot.log.retentionDays" && SettingKey<Int>.autopilotLogRetentionDays.defaultValue == 30)
        #expect(SettingKey<Int>.autopilotLogMaxMegabytes.name == "autopilot.log.maxMB" && SettingKey<Int>.autopilotLogMaxMegabytes.defaultValue == 200)
    }

    @Test func appAccessLevelsEncodeAsPlainStrings() throws {
        let data = try JSONEncoder().encode(["com.apple.mail": AutopilotAppAccessLevel.read])
        #expect(String(decoding: data, as: UTF8.self) == #"{"com.apple.mail":"read"}"#)
    }

    @Test func defaultAccessLevels() {
        #expect(AutopilotAppAccessDefaults.level(for: "com.apple.Notes") == .act)
        #expect(AutopilotAppAccessDefaults.level(for: "com.jetbrains.rider") == .launch)
        #expect(AutopilotAppAccessDefaults.level(for: "com.apple.systempreferences") == .deny)
        #expect(AutopilotAppAccessDefaults.level(for: "dev.qalm.qalm") == .deny)
        #expect(AutopilotAppAccessDefaults.level(for: "com.bank", category: "public.app-category.finance") == .deny)
        #expect(AutopilotAppAccessDefaults.level(for: "com.example.new") == nil)
        #expect(AutopilotAppAccessDefaults.needsWarning(bundleID: "com.apple.Passwords", to: .launch))
        #expect(!AutopilotAppAccessDefaults.needsWarning(bundleID: "com.apple.mail", to: .deny))
    }

    @Test func pricesNeverMakeATaskFree() throws {
        let table = AutopilotPriceTable(rows: [AutopilotModelPrice(model: "custom", inputPerMTok: 1, outputPerMTok: 2)])
        #expect(table.cost(of: Usage(inputTokens: 1_000_000), model: "custom") == 1)
        // A built-in model without a row uses the built-in price; an unknown one the default model's.
        #expect(abs(table.cost(of: Usage(inputTokens: 50_000), model: "claude-haiku-5-5") - 0.005) < 1e-12)
        #expect(table.cost(of: Usage(inputTokens: 1_000_000), model: "unknown") == 4)
        let row = AutopilotModelPrice(model: "x", inputPerMTok: 8, outputPerMTok: 16)
        #expect(row.cacheWritePerMTok == 10 && row.cacheReadPerMTok == 0.8)
        let decoded = try JSONDecoder().decode(AutopilotPriceTable.self, from: JSONEncoder().encode(AutopilotPriceTable.defaults))
        #expect(decoded == .defaults)
        #expect(AutopilotPriceTable.defaults.upserting(row).rows.count == 4)  // Opus, Haiku, Sonnet (r3), x
    }

    @Test func zeroOrNegativeUserRowsNeverMakeATaskFree() {
        let free = AutopilotPriceTable(rows: [
            AutopilotModelPrice(model: "claude-opus-5-5", inputPerMTok: 0, outputPerMTok: 0),
            AutopilotModelPrice(model: "custom", inputPerMTok: 1, outputPerMTok: -2),
            AutopilotModelPrice(model: "claude-haiku-5-5", inputPerMTok: 0.1, outputPerMTok: 0.5, cacheReadPerMTok: 0),
        ])
        #expect(!free.rows[0].isUsable && !free.rows[1].isUsable && !free.rows[2].isUsable)
        let usage = Usage(inputTokens: 1_000_000, outputTokens: 1_000_000)
        #expect(free.cost(of: usage, model: "claude-opus-5-5") == 24)      // built-in Opus
        #expect(free.cost(of: usage, model: "custom") == 24)               // default model, not free
        #expect(free.price(for: "claude-haiku-5-5") == AutopilotPriceTable.defaults.rows[1])
        #expect(AutopilotPriceTable.defaults.rows.allSatisfy { $0.isUsable })
    }

    @Test func rootsExpandTheTilde() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        #expect(AutopilotRoots.resolved(["~/Desktop"]) == [home.appendingPathComponent("Desktop").standardizedFileURL])
    }
}
