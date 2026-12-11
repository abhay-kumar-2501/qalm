import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct SettingsStoreTests {
    struct Custom: Codable, Sendable, Equatable {
        var name: String
        var values: [Double]
        var nested: [String: Int]
        var when: Date?
    }

    let directory = makeTempDirectory()
    var fileURL: URL { directory.appendingPathComponent("settings.json") }

    @Test func defaultsWhenEmpty() {
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.get(SettingKey("clipboard.maxItems", default: 500)) == 500)
        #expect(store.get(.featureEnabled(.claude)) == true)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func backgroundTasksAndAutomationsStartOffAndASavedValueWins() {
        let store = SettingsStore(fileURL: fileURL)
        for id in FeatureID.allCases {
            let expected = id != .autopilot && id != .automations
            #expect(store.get(.featureEnabled(id)) == expected, "\(id)")
        }
        store.set(.featureEnabled(.autopilot), true)
        store.set(.featureEnabled(.launcher), false)
        #expect(store.get(.featureEnabled(.autopilot)) == true)
        #expect(store.get(.featureEnabled(.launcher)) == false)
        store.flush()
        let reloaded = SettingsStore(fileURL: fileURL)
        #expect(reloaded.get(.featureEnabled(.autopilot)) == true)
        #expect(reloaded.get(.featureEnabled(.automations)) == false)
    }

    @Test func roundTripsManyTypesThroughDisk() throws {
        let intKey = SettingKey("clipboard.maxItems", default: 500)
        let boolKey = SettingKey("claude.copyFallback", default: false)
        let stringKey = SettingKey("claude.model", default: "claude-opus-5-5")
        let doubleKey = SettingKey("x.ratio", default: 0.5)
        let arrayKey = SettingKey("clipboard.excludedBundleIDs", default: ["com.apple.Passwords"])
        let optionalKey = SettingKey<String?>("x.optional", default: "set")
        let comboKey = SettingKey("x.combo", default: KeyCombo.k(49, [.control]))
        let custom = Custom(name: "q", values: [1, 2.5], nested: ["a": 1], when: Date(timeIntervalSince1970: 1_000_000))
        let customKey = SettingKey("x.custom", default: Custom(name: "", values: [], nested: [:], when: nil))

        let store = SettingsStore(fileURL: fileURL)
        store.set(intKey, 42)
        store.set(boolKey, true)
        store.set(stringKey, "claude-haiku-5-5")
        store.set(doubleKey, 0.25)
        store.set(arrayKey, ["a", "b"])
        store.set(optionalKey, nil)
        store.set(comboKey, .k(8, [.control, .option, .command]))
        store.set(customKey, custom)
        store.set(.hotkeyBindings, ["launcher.toggle": nil, "windows.leftHalf": .k(123, [.control, .option])])
        store.flush()

        let reloaded = SettingsStore(fileURL: fileURL)
        #expect(reloaded.get(intKey) == 42)
        #expect(reloaded.get(boolKey) == true)
        #expect(reloaded.get(stringKey) == "claude-haiku-5-5")
        #expect(reloaded.get(doubleKey) == 0.25)
        #expect(reloaded.get(arrayKey) == ["a", "b"])
        #expect(reloaded.get(optionalKey) == nil)
        #expect(reloaded.get(comboKey) == .k(8, [.control, .option, .command]))
        #expect(reloaded.get(customKey) == custom)
        let bindings = reloaded.get(.hotkeyBindings)
        #expect(bindings.keys.contains("launcher.toggle"))
        #expect(bindings["launcher.toggle"] == .some(nil))
        #expect(bindings["windows.leftHalf"] == .some(.k(123, [.control, .option])))
    }

    @Test func fileIsReadableJSONObject() throws {
        let store = SettingsStore(fileURL: fileURL)
        store.set(SettingKey("clipboard.maxItems", default: 500), 7)
        store.flush()
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        #expect(object?["clipboard.maxItems"] as? Int == 7)
    }

    @Test func debouncedWriteLands() async throws {
        let store = SettingsStore(fileURL: fileURL, debounce: .milliseconds(30))
        store.set(SettingKey("a.b", default: 0), 1)
        #expect(store.hasPendingWrite)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        await store.waitForPendingWrite()
        #expect(!store.hasPendingWrite)
        #expect(SettingsStore(fileURL: fileURL).get(SettingKey("a.b", default: 0)) == 1)
    }

    @Test func flushWithoutChangesWritesNothing() {
        let store = SettingsStore(fileURL: fileURL)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        store.set(SettingKey("a.b", default: 0), 0)   // equal to the default: no change
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func observersFireOnlyOnChange() {
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("clipboard.maxItems", default: 500)
        var seen: [Int] = []
        let token = store.observe(key) { seen.append($0) }
        store.set(key, 500)      // same as default: no change
        store.set(key, 10)
        store.set(key, 10)       // unchanged
        store.set(key, 11)
        #expect(seen == [10, 11])
        token.cancel()
        store.set(key, 12)
        #expect(seen == [10, 11])
    }

    @Test func releasingTokenStopsObservation() {
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("x.y", default: false)
        var count = 0
        var token: ObservationToken? = store.observe(key) { _ in count += 1 }
        store.set(key, true)
        #expect(token != nil)
        token = nil
        store.set(key, false)
        #expect(count == 1)
    }

    @Test func wrongTypeFallsBackToDefault() {
        let store = SettingsStore(fileURL: fileURL)
        store.set(SettingKey("x.v", default: "text"), "hello")
        #expect(store.get(SettingKey("x.v", default: 3)) == 3)
    }

    @Test func resetRestoresDefault() {
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("x.v", default: 3)
        store.set(key, 9)
        store.reset(key)
        #expect(store.get(key) == 3)
    }

    @Test func corruptFileIsSetAsideNotFatal() throws {
        try Data("{ not json".utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.get(SettingKey("x.v", default: 3)) == 3)
        #expect(store.damagedBackup != nil)
        #expect(SettingsStore.backups(in: directory).count == 1)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func damagedFileKeepsAtMostThreeTimestampedBackups() throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<5 {
            try Data("{ not json".utf8).write(to: fileURL)
            _ = SettingsStore(fileURL: fileURL, clock: { now })
            now.addTimeInterval(60)
        }
        let backups = SettingsStore.backups(in: directory)
        #expect(backups.count == SettingsStore.maxBackups)
        // The newest three survive: minutes 2, 3 and 4.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let expected = (2..<5).map { "settings.corrupt-" + formatter.string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double($0) * 60)) + "-01.json" }
        #expect(backups.map(\.lastPathComponent) == expected)
    }

    @Test func aLegacyBackupCountsAsTheOldestOne() throws {
        try Data("old".utf8).write(to: directory.appendingPathComponent("settings.corrupt.json"))
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<3 {
            try Data("{ not json".utf8).write(to: fileURL)
            _ = SettingsStore(fileURL: fileURL, clock: { now })
            now.addTimeInterval(1)
        }
        let names = SettingsStore.backups(in: directory).map(\.lastPathComponent)
        #expect(names.count == 3 && !names.contains("settings.corrupt.json"))
    }

    @Test func readableSettingsSurviveATruncatedFile() throws {
        let text = #"{"a.keep": 5, "b.name": "he said \"hi\"", "c.list": [1, 2, {"x": 3}], "d.cut": {"unfinished": "#
        try Data(text.utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.get(SettingKey("a.keep", default: 0)) == 5)
        #expect(store.get(SettingKey("b.name", default: "")) == #"he said "hi""#)
        #expect(store.get(SettingKey("c.list", default: [Int]())).isEmpty)   // not [Int]: a type mismatch uses the default
        #expect(store.recoveredKeyCount == 3)
        #expect(store.get(SettingKey("d.cut", default: "default")) == "default")
        #expect(store.damagedBackup != nil && store.hasBackup)
    }

    @Test func aFileThatIsNotAnObjectRecoversNothing() throws {
        try Data("[1, 2, 3]".utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.recoveredKeyCount == 0 && store.damagedBackup != nil)
    }

    @Test func aRecentBackupAndAFileAtLaunchMeanAnExistingInstallSoOnboardingIsSkipped() throws {
        let fresh = SettingsStore(fileURL: fileURL)
        #expect(OnboardingProgress.isDue(settings: fresh))
        try Data("{ not json".utf8).write(to: fileURL)
        let recovered = SettingsStore(fileURL: fileURL)
        #expect(recovered.fileExistedAtLaunch && recovered.hasRecentBackup())
        #expect(!OnboardingProgress.isDue(settings: recovered))
    }

    @Test func anOldBackupOrNoFileAtLaunchDoesNotSkipOnboarding() throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        try Data("{ not json".utf8).write(to: fileURL)
        _ = SettingsStore(fileURL: fileURL, clock: { now })
        // 40 days later: the backup is old, and a healthy file is there.
        now.addTimeInterval(40 * 86_400)
        try Data("{}".utf8).write(to: fileURL)
        let later = SettingsStore(fileURL: fileURL, clock: { now })
        #expect(later.hasBackup && !later.hasRecentBackup())
        #expect(OnboardingProgress.isDue(settings: later))
        // A recent backup but no settings file at launch is not an existing install either.
        try FileManager.default.removeItem(at: fileURL)
        let noFile = SettingsStore(fileURL: fileURL, clock: { now })
        now.addTimeInterval(-39 * 86_400)
        #expect(!noFile.fileExistedAtLaunch && OnboardingProgress.isDue(settings: noFile))
    }

    @Test func truncatedNumbersAndLiteralsAreNotRecovered() throws {
        try Data(#"{"a.ok": 7, "b.cut": 12"#.utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.recoveredKeyCount == 1)
        #expect(store.get(SettingKey("a.ok", default: 0)) == 7)
        #expect(store.get(SettingKey("b.cut", default: 0)) == 0)
    }

    @Test func aDamagedFileThatCannotBeMovedAsideIsNeverOverwritten() throws {
        struct Refused: Error {}
        try Data(#"{"a.ok": 7, "b.cut": "#.utf8).write(to: fileURL)
        let before = try Data(contentsOf: fileURL)
        let store = SettingsStore(fileURL: fileURL, moveFile: { _, _ in throw Refused() })
        #expect(store.damagedBackup == nil)
        store.set(SettingKey("x.v", default: 0), 5)
        store.flush()
        #expect(try Data(contentsOf: fileURL) == before)
    }

    @Test func theNoticeSaysWhenSomeSettingsWereRecovered() {
        let url = URL(fileURLWithPath: "/tmp/b.json")
        #expect(SettingsDamageNotice.make(backup: url, recovered: 0) { _ in }.message == "qalm's settings file was damaged, so default settings were restored.")
        #expect(SettingsDamageNotice.make(backup: url, recovered: 3) { _ in }.message.contains("Some settings were recovered"))
    }

    final class Revealed: @unchecked Sendable { var url: URL? }

    @Test func theDamageNoticeSaysWhatHappenedAndOffersTheBackup() {
        let backup = URL(fileURLWithPath: "/tmp/settings.corrupt-x.json")
        let revealed = Revealed()
        let notice = SettingsDamageNotice.make(backup: backup) { revealed.url = $0 }
        #expect(notice.message == "qalm's settings file was damaged, so default settings were restored.")
        #expect(notice.actions.map(\.title) == ["Show Backup in Finder"])
        notice.actions[0].run()
        #expect(revealed.url == backup)
        #expect(SettingsDamageNotice.make(backup: nil) { _ in }.actions.isEmpty)
    }

    @Test func largeIntegersSurvive() {
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("x.big", default: Int64(0))
        store.set(key, Int64.max)
        store.flush()
        #expect(SettingsStore(fileURL: fileURL).get(key) == Int64.max)
    }

    // MARK: Never lose settings (audit ST-4, ST-5, ST-9, ST-41)

    @Test func aFileThatCannotBeReadIsNeverOverwritten() throws {
        let original = Data(#"{"x.v": 42, "feature.claude.enabled": false}"#.utf8)
        try original.write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL, readFile: { _ in
            throw CocoaError(.fileReadNoPermission, userInfo: [NSUnderlyingErrorKey: POSIXError(.EACCES)])
        })
        #expect(store.isUnreadable && store.writesBlocked)
        #expect(store.fileExistedAtLaunch)              // an existing install, not a new one
        let key = SettingKey("x.v", default: 0)
        store.set(key, 5)
        #expect(store.get(key) == 5)                    // the change works for this launch
        store.flush()
        #expect(try Data(contentsOf: fileURL) == original)
    }

    @Test func onlyAMissingFileCountsAsNoFile() {
        #expect(SettingsStore.isMissingFile(CocoaError(.fileReadNoSuchFile)))
        #expect(SettingsStore.isMissingFile(POSIXError(.ENOENT)))
        #expect(SettingsStore.isMissingFile(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                                                    userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOTDIR) as NSError])))
        #expect(!SettingsStore.isMissingFile(CocoaError(.fileReadNoPermission)))
        #expect(!SettingsStore.isMissingFile(CocoaError(.fileReadCorruptFile)))
        #expect(!SettingsStore.isMissingFile(POSIXError(.EIO)))
        // No file at all: nothing is blocked and the first change is saved.
        let fresh = SettingsStore(fileURL: fileURL)
        #expect(!fresh.writesBlocked && !fresh.isUnreadable && !fresh.fileExistedAtLaunch)
    }

    @Test func aDamagedFileMovedAsideStillCountsAsAnExistingInstall() throws {
        try Data("{ not json".utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        #expect(store.damagedBackup != nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))   // a disk check now would say "new"
        #expect(store.fileExistedAtLaunch)
    }

    @Test func aFailedSaveIsReportedOnceAndNotSilently() throws {
        // A file where the folder should be: the folder can't be made, so every save fails.
        let blocker = directory.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let missing: (URL) throws -> Data = { _ in throw CocoaError(.fileReadNoSuchFile) }
        let store = SettingsStore(fileURL: blocker.appendingPathComponent("settings.json"), readFile: missing)
        #expect(!store.writesBlocked)
        var reports = 0
        store.onSaveFailure = { reports += 1 }
        store.set(SettingKey("x.v", default: 0), 1)
        store.flush()
        #expect(reports == 1)
        store.set(SettingKey("x.v", default: 0), 2)
        store.flush()
        #expect(reports == 1)                            // one notice per launch, not one per save
        // A hook installed after the failure still hears about it.
        let late = SettingsStore(fileURL: blocker.appendingPathComponent("settings.json"), readFile: missing)
        late.set(SettingKey("x.v", default: 0), 3)
        late.flush()
        var lateReports = 0
        late.onSaveFailure = { lateReports += 1 }
        #expect(lateReports == 1)
    }

    @Test func theFileNoticesArePlainAndOfferTheFile() {
        let file = URL(fileURLWithPath: "/tmp/settings.json")
        let revealed = Revealed()
        let blocked = SettingsFileNotice.blocked(file: file) { revealed.url = $0 }
        #expect(blocked.message == SettingsFileNotice.blockedMessage)
        #expect(!blocked.message.contains("JSON") && !blocked.message.contains("error"))
        blocked.actions[0].run()
        #expect(revealed.url == file)
        #expect(SettingsFileNotice.saveFailed().id == SettingsFileNotice.saveFailedID)
    }

    @Test func settingTheDefaultReplacesAValueThatCannotBeRead() throws {
        try Data(#"{"x.number": "oops"}"#.utf8).write(to: fileURL)
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("x.number", default: 5)
        #expect(store.get(key) == 5)                    // unreadable: reads as the default
        store.set(key, 5)
        #expect(store.hasPendingWrite)
        store.flush()
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        #expect(saved?["x.number"] as? Int == 5)
        // Setting a readable value to what it already is still writes nothing.
        let again = SettingsStore(fileURL: fileURL)
        again.set(key, 5)
        #expect(!again.hasPendingWrite)
    }
}
