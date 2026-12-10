import AppKit
import CoreLocation
import Foundation
import Security
import Testing
@testable import QalmCore

private final class MemorySecrets: SecretStoring, @unchecked Sendable {
    struct Refused: Error, CustomStringConvertible { var description: String { "Keychain error -25308: raw" } }
    private let lock = NSLock()
    private var items: [String: String] = [:]
    var failWrites = false
    func read(account: String) throws -> String? { lock.withLock { items[account] } }
    func write(_ value: String, account: String) throws {
        if failWrites { throw Refused() }
        lock.withLock { items[account] = value }
    }
    func delete(account: String) throws { _ = lock.withLock { items.removeValue(forKey: account) } }
}

private func checker(status: Int, capture: (@Sendable (URLRequest) -> Void)? = nil) -> APIKeyChecker {
    APIKeyChecker { request in
        capture?(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(), response)
    }
}

private let goodKey = "sk-ant-api03-abcdef"

@MainActor @Suite struct APIKeyDraftTests {
    @Test func typedKeyIsSavedOnContinue() {
        let secrets = MemorySecrets()
        let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: 200))
        model.draft = "  \(goodKey)  "
        #expect(model.hasUnsavedDraft)
        #expect(model.commit())                       // what Continue and disappear both call
        #expect(try! secrets.read(account: KeychainStore.anthropicAPIKeyAccount) == goodKey)
        #expect(model.draft.isEmpty && model.saved && !model.hasUnsavedDraft)
    }

    @Test func emptyDraftCommitsNothingAndLetsTheUserLeave() {
        let secrets = MemorySecrets()
        let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: 200))
        #expect(model.commit())
        #expect(!model.saved)
    }

    @Test func wrongPrefixIsNotSavedAndBlocksContinue() {
        let secrets = MemorySecrets()
        let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: 200))
        model.draft = "hello-not-a-key"
        #expect(!model.commit())
        #expect(model.status == .checked(.badFormat))
        #expect(!secrets.exists(account: KeychainStore.anthropicAPIKeyAccount))
        #expect(model.draft == "hello-not-a-key")     // the text is kept, not thrown away
    }

    @Test func keychainFailureShowsAPlainSentence() {
        let secrets = MemorySecrets()
        secrets.failWrites = true
        let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: 200))
        model.draft = goodKey
        #expect(!model.commit())
        #expect(model.status == .failure(APIKeyDraftModel.saveFailed))
        #expect(!APIKeyDraftModel.saveFailed.contains("-25308"))
        #expect(model.draft == goodKey)
    }

    @Test func validationStates() async {
        for (status, expected) in [(200, APIKeyCheckResult.works), (401, .rejected), (403, .rejected),
                                   (429, .busy), (500, .busy), (529, .busy), (404, .unreachable)] {
            let secrets = MemorySecrets()
            let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: status))
            model.draft = goodKey
            model.commit()
            await model.runCheck()
            #expect(model.status == .checked(expected), "HTTP \(status)")
        }
    }

    @Test func aCheckThatIsCancelledDoesNotStayOnChecking() async {
        let slow = APIKeyChecker { _ in try await Task.sleep(for: .seconds(60)); throw URLError(.timedOut) }
        let secrets = MemorySecrets()
        let model = APIKeyDraftModel(secrets: secrets, checker: slow)
        model.draft = goodKey
        model.commit()
        for _ in 0..<50 where model.status != .checking { await Task.yield() }
        #expect(model.status == .checking)
        model.cancelChecks()                       // the pane went away
        #expect(model.status == .idle)
        for _ in 0..<20 { await Task.yield() }
        #expect(model.status == .idle)             // and the cancelled task does not bring it back
        #expect(model.saved)
    }

    @Test func aKeychainThatDoesNotAnswerNeverReadsAsNoKey() {
        final class Locked: SecretPresenceChecking, @unchecked Sendable {
            var answer = SecretPresence.unreadable
            func read(account: String) throws -> String? { throw KeychainError(status: errSecInteractionNotAllowed) }
            func write(_ value: String, account: String) throws {}
            func delete(account: String) throws {}
            func presence(account: String) -> SecretPresence { answer }
        }
        let secrets = Locked()
        let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: 200))
        model.refresh()
        #expect(!model.saved)
        #expect(model.status == .failure(APIKeyDraftModel.readFailed))
        #expect(APIKeyDraftModel.readFailed.hasPrefix("Couldn't read the keychain"))
        // Unlocked later: the message goes away and the saved key shows.
        secrets.answer = .stored
        model.refresh()
        #expect(model.saved && model.status == .idle)
    }

    @Test func keychainStatusesMapToThreeAnswers() {
        #expect(KeychainStore.presence(for: errSecSuccess) == .stored)
        #expect(KeychainStore.presence(for: errSecItemNotFound) == .absent)
        #expect(KeychainStore.presence(for: errSecInteractionNotAllowed) == .unreadable)
        #expect(KeychainStore.presence(for: errSecAuthFailed) == .unreadable)
    }

    @Test func theBusyMessageIsTwoSentences() {
        #expect(APIKeyCheckResult.busy.message == "Anthropic is busy. Try again later.")
    }

    @Test func constructingTheModelDoesNotQueryTheKeychain() {
        final class Counting: SecretStoring, @unchecked Sendable {
            var existsCalls = 0
            func read(account: String) throws -> String? { nil }
            func write(_ value: String, account: String) throws {}
            func delete(account: String) throws {}
            func exists(account: String) -> Bool { existsCalls += 1; return false }
        }
        let secrets = Counting()
        _ = APIKeyDraftModel(secrets: secrets)
        #expect(secrets.existsCalls == 0)
    }

    @Test func offlineIsUnreachableNotRejected() async {
        let offline = APIKeyChecker { _ in throw URLError(.notConnectedToInternet) }
        let secrets = MemorySecrets()
        try? secrets.write(goodKey, account: KeychainStore.anthropicAPIKeyAccount)
        let model = APIKeyDraftModel(secrets: secrets, checker: offline)
        await model.runCheck()
        #expect(model.status == .checked(.unreachable))
        #expect(APIKeyCheckResult.unreachable.message == "Couldn't reach Anthropic — check your connection")
        #expect(APIKeyCheckResult.rejected.message == "Anthropic rejected this key")
        #expect(APIKeyCheckResult.works.message == "Key works")
    }

    @Test func badFormatMakesNoRequest() async {
        let box = RequestBox()
        let probe = APIKeyChecker { _ in box.called = true; throw URLError(.cancelled) }
        let result = await probe.check("nope")
        #expect(result == .badFormat)
        #expect(!box.called)
    }

    @Test func requestIsAFreeModelsListWithTheRightHeadersAndNoKeyInTheURL() async {
        let box = RequestBox()
        let probe = APIKeyChecker { request in
            box.request = request
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        _ = await probe.check(goodKey)
        let request = try! #require(box.request)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == goodKey)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.httpBody == nil)
        #expect(!(request.url?.absoluteString.contains(goodKey) ?? true))
        #expect(APIKeyChecker.keysPage.absoluteString == "https://console.anthropic.com/settings/keys")
    }
}

private final class StatusTable: @unchecked Sendable {
    var values: [Permission: PermissionStatus]
    init(_ values: [Permission: PermissionStatus]) { self.values = values }
}

private final class RequestBox: @unchecked Sendable {
    var called = false
    var request: URLRequest?
}

@MainActor @Suite struct ResetAndRemovalTests {
    @Test func resetAllRestoresDefaultsAndNotifies() {
        let dir = makeTempDirectory()
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.json"))
        let a = SettingKey("x.a", default: 1)
        let b = SettingKey("x.b", default: "d")
        let kept = SettingKey("x.kept", default: false)
        store.set(a, 5); store.set(b, "e"); store.set(kept, true)
        var notified = 0
        let token = store.observe(a) { _ in notified += 1 }
        store.resetAll(keeping: ["x.kept"])
        #expect(store.get(a) == 1 && store.get(b) == "d")
        #expect(store.get(kept) == true)
        #expect(notified == 1)
        _ = token
    }

    @Test func resetAllPersists() async {
        let dir = makeTempDirectory()
        let url = dir.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: url)
        let a = SettingKey("x.a", default: 1)
        store.set(a, 5)
        store.flush()
        store.resetAll()
        store.flush()
        #expect(SettingsStore(fileURL: url).get(a) == 1)
    }

    /// A stand-in Trash inside a temp folder, so tests never fill the user's real Trash.
    private func fakeTrash(_ root: URL) -> (URL) throws -> Void {
        { url in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: root.appendingPathComponent(url.lastPathComponent))
        }
    }

    @Test func removeAllMovesOnlyQalmsFolderTempFolderToTrashAndDeletesKey() throws {
        let parent = makeTempDirectory()
        let qalm = parent.appendingPathComponent("qalm")
        let other = parent.appendingPathComponent("OtherApp")
        let temp = parent.appendingPathComponent("qalm-clipboard")
        for d in [qalm, other, temp] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: qalm.appendingPathComponent("settings.json"))
        try Data("y".utf8).write(to: other.appendingPathComponent("keep.txt"))
        let secrets = MemorySecrets()
        try secrets.write(goodKey, account: KeychainStore.anthropicAPIKeyAccount)
        let trashRoot = parent.appendingPathComponent("FakeTrash")
        let outcome = AppDataRemoval.removeAll(directory: qalm, secrets: secrets, temporaryFolders: [temp], trash: fakeTrash(trashRoot))
        #expect(outcome.isComplete)
        // Recoverable: the data is in the Trash, not deleted.
        #expect(try String(contentsOf: trashRoot.appendingPathComponent("qalm/settings.json"), encoding: .utf8) == "x")
        #expect(FileManager.default.fileExists(atPath: trashRoot.appendingPathComponent("qalm-clipboard").path))
        #expect(!FileManager.default.fileExists(atPath: qalm.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        #expect(FileManager.default.fileExists(atPath: other.appendingPathComponent("keep.txt").path))
        #expect(!secrets.exists(account: KeychainStore.anthropicAPIKeyAccount))
    }

    @Test func aFailedFolderDeleteIsReportedAndSaysNotToForgetSettings() throws {
        let parent = makeTempDirectory()
        let qalm = parent.appendingPathComponent("qalm")
        try FileManager.default.createDirectory(at: qalm, withIntermediateDirectories: true)
        struct Refused: Error {}
        let outcome = AppDataRemoval.removeAll(directory: qalm, secrets: MemorySecrets(), temporaryFolders: [],
                                               trash: { _ in throw Refused() }, move: { _, _ in throw Refused() })
        #expect(!outcome.folderRemoved)          // the caller must keep settings in memory and save them as usual
        #expect(!outcome.isComplete)
        #expect(FileManager.default.fileExists(atPath: qalm.path))
    }

    @Test func whenTheTrashFailsTheFolderIsMovedAsideAndNeverDeleted() throws {
        let parent = makeTempDirectory()
        let qalm = parent.appendingPathComponent("qalm")
        try FileManager.default.createDirectory(at: qalm, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: qalm.appendingPathComponent("settings.json"))
        struct NoTrash: Error {}
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let outcome = AppDataRemoval.removeAll(directory: qalm, secrets: MemorySecrets(), temporaryFolders: [],
                                               now: { when }, trash: { _ in throw NoTrash() })
        #expect(outcome.folderRemoved && outcome.isComplete)
        let aside = try #require(outcome.movedAsideTo.first)
        #expect(aside.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL)
        #expect(aside.lastPathComponent.hasPrefix("qalm-removed-"))
        #expect(!FileManager.default.fileExists(atPath: qalm.path))
        #expect(try String(contentsOf: aside.appendingPathComponent("settings.json"), encoding: .utf8) == "x")
    }

    @Test func removeAllRefusesTheRealFolderUnderATestProcess() throws {
        #expect(RealDirectoryTrap.isTestProcess)
        let secrets = MemorySecrets()
        try secrets.write(goodKey, account: KeychainStore.anthropicAPIKeyAccount)
        final class Calls: @unchecked Sendable { var count = 0 }
        let calls = Calls()
        let outcome = AppDataRemoval.removeAll(directory: SettingsStore.defaultDirectory, secrets: secrets, temporaryFolders: [],
                                               trash: { _ in calls.count += 1 }, move: { _, _ in calls.count += 1 })
        #expect(outcome.refusal == .refusedInTestProcess)
        #expect(!outcome.folderRemoved && !outcome.isComplete)
        #expect(calls.count == 0)
        #expect(secrets.exists(account: KeychainStore.anthropicAPIKeyAccount))   // nothing at all was touched
    }

    @Test func removalNeedsTheWordRemoveTyped() {
        #expect(AppDataRemoval.confirmationMatches("remove"))
        #expect(AppDataRemoval.confirmationMatches("  Remove \n"))
        for wrong in ["", "remov", "removed", "remove all", "yes", "re move"] { #expect(!AppDataRemoval.confirmationMatches(wrong)) }
    }

    @Test func anAppUnderAFolderCalledPackageTestsIsNotATestProcess() {
        let exe = "/Users/x/PackageTests/qalm.app/Contents/MacOS/qalm"
        #expect(!RealDirectoryTrap.looksLikeTestProcess(environment: [:], processName: "qalm", arguments: [exe],
                                                        bundlePaths: ["/Users/x/PackageTests/qalm.app"], hasXCTestCase: false))
        #expect(RealDirectoryTrap.looksLikeTestProcess(environment: [:], processName: "qalm", arguments: [exe, "/b/qalmPackageTests.xctest"],
                                                       bundlePaths: [], hasXCTestCase: false))
        #expect(RealDirectoryTrap.looksLikeTestProcess(environment: [:], processName: "swiftpm-testing-helper", arguments: [],
                                                       bundlePaths: [], hasXCTestCase: false))
        #expect(RealDirectoryTrap.looksLikeTestProcess(environment: ["SWIFT_TESTING": "1"], processName: "qalm", arguments: [],
                                                       bundlePaths: [], hasXCTestCase: false))
    }

    @Test func returnNeverConfirmsRemoval() {
        #expect(AppDataRemoval.sheetDefaultButton == .cancel)
        #expect(!AppDataRemoval.confirmationMatches(""))   // the Remove button is disabled until "remove" is typed
    }

    @Test func theRealFolderIsRecognisedWhateverTheSpelling() {
        let real = SettingsStore.defaultDirectory
        #expect(RealDirectoryTrap.isRealDirectory(real))
        #expect(RealDirectoryTrap.isRealDirectory(real.appendingPathComponent("Sub/../settings.json")))
        #expect(!RealDirectoryTrap.isRealDirectory(real.deletingLastPathComponent().appendingPathComponent("qalm-removed-1")))
        #expect(!RealDirectoryTrap.isRealDirectory(makeTempDirectory().appendingPathComponent("qalm")))
    }

    @Test func aKeyThatCannotBeRemovedIsReported() throws {
        final class Stuck: SecretStoring, @unchecked Sendable {
            func read(account: String) throws -> String? { "k" }
            func write(_ value: String, account: String) throws {}
            func delete(account: String) throws { throw MemorySecrets.Refused() }
        }
        let parent = makeTempDirectory()
        let outcome = AppDataRemoval.removeAll(directory: parent.appendingPathComponent("qalm"), secrets: Stuck(), temporaryFolders: [])
        #expect(outcome.folderRemoved)           // nothing to delete counts as removed
        #expect(outcome.keysNotRemoved == [KeychainStore.anthropicAPIKeyAccount])
        #expect(!outcome.isComplete)
    }

    @Test func removeAllRefusesFoldersThatAreNotQalms() {
        let dir = makeTempDirectory()
        let outcome = AppDataRemoval.removeAll(directory: dir, secrets: MemorySecrets(),
                                               temporaryFolders: [dir.appendingPathComponent("Documents")])
        #expect(!outcome.folderRemoved && !outcome.temporaryRemoved)
        #expect(FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func resetKeepsMigrationMarkersPrivacyChoicesAndUserContent() {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let kept = ["hotkeys.schemaVersion", "hotkeys.bindings.v1", "clipboard.excludedBundleIDs", "launcher.quicklinks",
                    "launcher.calcHistory", "launcher.emojiRecents", "scale.calibration.v3", "scale.calibration.v2", "capture.recentColors",
                    "time.recentDurations", "time.timers", "app.onboardingCompleted", "shell.v2NoticeShown"]
        for name in kept { store.set(SettingKey<[String]>(name, default: []), ["x"]) }
        let reset = SettingKey<[String]>("windows.switcherStyle", default: [])
        store.set(reset, ["y"])
        store.set(.featureEnabled(.clipboard), false)
        store.set(.featureEnabled(.windows), false)
        store.resetAll(keeping: SettingsReset.kept)
        for name in kept { #expect(store.get(SettingKey<[String]>(name, default: [])) == ["x"], "\(name)") }
        #expect(store.get(.featureEnabled(.clipboard)) == false)   // the clipboard switch is kept
        #expect(store.get(.featureEnabled(.windows)) == true)      // other switches reset
        #expect(store.get(reset) == [])
    }

    @Test func resetKeepsTheClipboardPauseRetentionCalibrationAndAutomationsPause() {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let paused = SettingKey<Bool>("clipboard.paused", default: false)
        let days = SettingKey<Int>("clipboard.maxAgeDays", default: 7)
        let calibration = SettingKey<[String: Double]>("scale.calibration.v2", default: [:])
        let automationsPaused = SettingKey<Bool>("automations.paused", default: false)
        store.set(paused, true)
        store.set(days, 30)
        store.set(calibration, ["x": 2])
        store.set(automationsPaused, true)
        store.set(SettingKey<Int>("scale.maxRaw", default: 0), 5)       // retired: goes
        store.set(SettingKey<[String]>("scale.history", default: []), ["a"])
        store.resetAll(keeping: SettingsReset.kept)
        #expect(store.get(paused) == true)
        #expect(store.get(days) == 30)
        #expect(store.get(calibration) == ["x": 2])
        #expect(store.get(automationsPaused) == true)
        #expect(store.get(SettingKey<Int>("scale.maxRaw", default: 0)) == 0)
        #expect(store.get(SettingKey<[String]>("scale.history", default: [])) == [])
        #expect(!SettingsReset.kept.contains("scale.history") && !SettingsReset.kept.contains("scale.maxRaw"))
    }

    /// The names QalmCore can see are the real constants' names, and every name is listed once.
    @Test func keptNamesComeFromDeclaredKeysAndAreUnique() {
        let all = SettingsReset.coreKept + SettingsReset.moduleKept
        #expect(Set(all).count == all.count)
        #expect(SettingsReset.coreKept.contains(SettingKey<Bool>.onboardingCompleted.name))
        #expect(SettingsReset.coreKept.contains(SettingKey<Bool>.featureEnabled(.clipboard).name))
        #expect(SettingsReset.coreKept.contains(SettingKey<[CommandUsageRecord]>.launcherUsage.name))
        #expect(SettingsReset.kept == Set(all))
    }
}

@MainActor @Suite struct PermissionRecheckTests {
    @Test func grantsMadeElsewhereAreDetectedWhenQalmBecomesActive() {
        let center = NotificationCenter()
        let statuses = StatusTable([.calendar: .notDetermined, .location: .denied])
        let permissions = PermissionCenter(notificationCenter: center) { statuses.values[$0] ?? .denied }
        var seen: [Permission: PermissionStatus] = [:]
        let token = permissions.observe { p, s in seen[p] = s }
        statuses.values[.calendar] = .granted
        statuses.values[.location] = .granted
        statuses.values[.contacts] = .granted
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(seen[.calendar] == .granted)
        #expect(seen[.location] == .granted)
        #expect(seen[.contacts] == .granted)
        token.cancel()
    }

    @Test func aWhenInUseLocationGrantCountsAsGranted() {
        // `.authorizedWhenInUse` is marked unavailable in the macOS SDK, but the system can still report it (raw value 4).
        let whenInUse = CLAuthorizationStatus(rawValue: 4)!
        #expect(PermissionCenter.map(whenInUse) == .granted)
        #expect(PermissionCenter.map(CLAuthorizationStatus.authorizedAlways) == .granted)
        #expect(PermissionCenter.map(CLAuthorizationStatus.denied) == .denied)
        #expect(PermissionCenter.map(CLAuthorizationStatus.notDetermined) == .notDetermined)
    }

    @Test func unchangedStatusIsNotReported() {
        let center = NotificationCenter()
        let permissions = PermissionCenter(notificationCenter: center) { _ in .denied }
        var count = 0
        let token = permissions.observe { _, _ in count += 1 }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(count == 0)
        token.cancel()
    }

    @Test func noListenerWhileNobodyObserves() {
        let center = NotificationCenter()
        var asked = 0
        _ = PermissionCenter(notificationCenter: center) { _ in asked += 1; return .denied }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(asked == 0)
    }

    @Test func promptOnTheFirstAskOnlyThenSettings() {
        var axPrompts = 0, screenPrompts = 0
        var opened: [URL] = []
        let permissions = PermissionCenter(
            notificationCenter: NotificationCenter(), statusOverride: { _ in .denied },
            actions: .init(promptAccessibility: { axPrompts += 1 }, promptScreenRecording: { screenPrompts += 1 },
                           open: { opened.append($0) }))
        permissions.request(.accessibility)
        #expect(axPrompts == 1 && opened.isEmpty)          // first ask: the prompt only
        permissions.request(.accessibility)
        permissions.request(.accessibility)
        #expect(axPrompts == 1 && opened.count == 2)       // later asks: Settings only
        #expect(opened.allSatisfy { $0.absoluteString.hasSuffix("Privacy_Accessibility") })
        permissions.request(.screenRecording)
        #expect(screenPrompts == 1 && opened.count == 2)
        permissions.request(.screenRecording)
        #expect(screenPrompts == 1 && opened.count == 3)
    }

    @Test func nothingIsAskedWhenAlreadyGranted() {
        var calls = 0
        let permissions = PermissionCenter(
            notificationCenter: NotificationCenter(), statusOverride: { _ in .granted },
            actions: .init(promptAccessibility: { calls += 1 }, promptScreenRecording: { calls += 1 }, open: { _ in calls += 1 }))
        permissions.request(.accessibility)
        permissions.request(.screenRecording)
        #expect(calls == 0)
    }
}

@MainActor @Suite struct PaneRebuildAndOnboardingTests {
    @Test func aPaneIsRebuiltOnlyWhenItsOwnSwitchFlips() {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let watcher = FeatureSwitchWatcher(settings: store)
        var built: [FeatureID] = []
        let host = FeaturePaneHost<Int>(watcher: watcher) { id in built.append(id); return built.count }
        let first = host.pane(for: .clipboard)
        #expect(host.pane(for: .clipboard) == first)                // re-render: same pane, not rebuilt
        #expect(built == [.clipboard])
        store.set(.featureEnabled(.windows), false)                 // another feature's switch
        #expect(host.pane(for: .clipboard) == first)
        store.set(.featureEnabled(.clipboard), false)               // its own switch
        let second = host.pane(for: .clipboard)
        #expect(second != first && built == [.clipboard, .clipboard])
        store.set(.featureEnabled(.clipboard), false)               // no change, no rebuild
        #expect(host.pane(for: .clipboard) == second)
        store.set(.featureEnabled(.clipboard), true)
        #expect(host.pane(for: .clipboard) != second)
        #expect(watcher.revision(.windows) == 1)
    }

    @Test func onboardingResumesAtTheLastStep() {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        #expect(OnboardingProgress.resumeStep(store) == .welcome)
        OnboardingProgress.record(.apiKey, in: store)
        #expect(OnboardingProgress.resumeStep(store) == .apiKey)
        OnboardingProgress.finish(store)
        #expect(OnboardingProgress.resumeStep(store) == .welcome)
    }

    @Test func appPickerKeepsOrderAndSkipsDuplicates() {
        #expect(AppNames.merged(["a", "b"], with: ["b", "c", "c"]) == ["a", "b", "c"])
    }
}

/// The setup guide passes over the Accessibility step once it is granted, both ways.
@Test func onboardingSkipsTheAccessibilityStepWhenGranted() {
    #expect(OnboardingStep.welcome.moved(by: 1, accessibilityGranted: true) == .screenRecording)
    #expect(OnboardingStep.screenRecording.moved(by: -1, accessibilityGranted: true) == .welcome)
    #expect(OnboardingStep.welcome.moved(by: 1, accessibilityGranted: false) == .accessibility)
    #expect(OnboardingStep.launchAtLogin.moved(by: 1, accessibilityGranted: true) == .launchAtLogin)
    #expect(OnboardingStep.welcome.moved(by: -1, accessibilityGranted: true) == .welcome)
}
