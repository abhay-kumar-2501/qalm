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
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("settings.corrupt.json").path))
    }

    @Test func largeIntegersSurvive() {
        let store = SettingsStore(fileURL: fileURL)
        let key = SettingKey("x.big", default: Int64(0))
        store.set(key, Int64.max)
        store.flush()
        #expect(SettingsStore(fileURL: fileURL).get(key) == Int64.max)
    }
}
