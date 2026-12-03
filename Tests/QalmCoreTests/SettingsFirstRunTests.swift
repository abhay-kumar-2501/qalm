import AppKit
import Foundation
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
                                   (500, .unreachable), (529, .unreachable)] {
            let secrets = MemorySecrets()
            let model = APIKeyDraftModel(secrets: secrets, checker: checker(status: status))
            model.draft = goodKey
            model.commit()
            await model.runCheck()
            #expect(model.status == .checked(expected), "HTTP \(status)")
        }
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
        let box = Box()
        let probe = APIKeyChecker { _ in box.called = true; throw URLError(.cancelled) }
        let result = await probe.check("nope")
        #expect(result == .badFormat)
        #expect(!box.called)
    }

    @Test func requestIsAFreeModelsListWithTheRightHeadersAndNoKeyInTheURL() async {
        let box = Box()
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

private final class Box: @unchecked Sendable {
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

    @Test func removeAllDeletesOnlyQalmsFolderAndKey() throws {
        let parent = makeTempDirectory()
        let qalm = parent.appendingPathComponent("qalm")
        let other = parent.appendingPathComponent("OtherApp")
        for d in [qalm, other] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: qalm.appendingPathComponent("settings.json"))
        try Data("y".utf8).write(to: other.appendingPathComponent("keep.txt"))
        let secrets = MemorySecrets()
        try secrets.write(goodKey, account: KeychainStore.anthropicAPIKeyAccount)
        try AppDataRemoval.removeAll(directory: qalm, secrets: secrets)
        #expect(!FileManager.default.fileExists(atPath: qalm.path))
        #expect(FileManager.default.fileExists(atPath: other.appendingPathComponent("keep.txt").path))
        #expect(!secrets.exists(account: KeychainStore.anthropicAPIKeyAccount))
    }

    @Test func removeAllRefusesAFolderThatIsNotNamedQalm() {
        let dir = makeTempDirectory()
        #expect(throws: AppDataRemoval.Failure.unsafeFolder) {
            try AppDataRemoval.removeAll(directory: dir, secrets: MemorySecrets())
        }
        #expect(FileManager.default.fileExists(atPath: dir.path))
    }
}

@MainActor @Suite struct PermissionRecheckTests {
    @Test func grantsMadeElsewhereAreDetectedWhenQalmBecomesActive() {
        let center = NotificationCenter()
        var statuses: [Permission: PermissionStatus] = [.calendar: .notDetermined, .location: .denied]
        let permissions = PermissionCenter(notificationCenter: center) { statuses[$0] ?? .denied }
        var seen: [Permission: PermissionStatus] = [:]
        let token = permissions.observe { p, s in seen[p] = s }
        statuses[.calendar] = .granted
        statuses[.location] = .granted
        statuses[.contacts] = .granted
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(seen[.calendar] == .granted)
        #expect(seen[.location] == .granted)
        #expect(seen[.contacts] == .granted)
        token.cancel()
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
        #expect(PermissionCenter.requestAction(alreadyPrompted: false) == .showPrompt)
        #expect(PermissionCenter.requestAction(alreadyPrompted: true) == .openSettings)
    }
}

@MainActor @Suite struct PaneRebuildAndOnboardingTests {
    @Test func aPaneKeyChangesWhenItsSwitchFlips() {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let watcher = FeatureSwitchWatcher(settings: store)
        let before = watcher.revision(.clipboard)
        store.set(.featureEnabled(.clipboard), false)
        #expect(watcher.revision(.clipboard) == before + 1)
        #expect(watcher.revision(.windows) == 0)
        store.set(.featureEnabled(.clipboard), false)       // same value: no rebuild
        #expect(watcher.revision(.clipboard) == before + 1)
        store.set(.featureEnabled(.clipboard), true)
        #expect(watcher.revision(.clipboard) == before + 2)
        store.resetAll()                                     // a reset flipping it back also rebuilds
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
