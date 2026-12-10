import Foundation
import Observation

/// What sits behind the API key field in Settings and onboarding: the text being typed, the saved
/// state, and the result of checking the key. A typed key is saved when the user leaves the field
/// (Save, Return, Continue, closing the pane), so it is never silently thrown away.
@MainActor @Observable public final class APIKeyDraftModel {
    public enum Status: Equatable, Sendable {
        case idle
        case checking
        case checked(APIKeyCheckResult)
        /// A sentence for the user, never a raw system error.
        case failure(String)
    }

    public static let saveFailed = "Couldn't save the key. Unlock your Mac's keychain and try again."
    public static let removeFailed = "Couldn't remove the key. Unlock your Mac's keychain and try again."
    public static let readFailed = "Couldn't read the keychain, so qalm can't tell if a key is saved. Unlock your Mac's keychain and try again."

    public var draft = ""
    public private(set) var saved = false
    public private(set) var status: Status = .idle

    @ObservationIgnored private let secrets: any SecretStoring
    @ObservationIgnored private let checker: APIKeyChecker
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    public init(secrets: any SecretStoring, checker: APIKeyChecker = APIKeyChecker()) {
        self.secrets = secrets
        self.checker = checker
        // No Keychain query here: this runs whenever a view is rebuilt. The field calls `refresh()` once, on appear.
    }

    public var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Something has been typed that is not saved yet.
    public var hasUnsavedDraft: Bool { !trimmedDraft.isEmpty }

    public func refresh() {
        let account = KeychainStore.anthropicAPIKeyAccount
        let presence = (secrets as? any SecretPresenceChecking)?.presence(account: account)
            ?? (secrets.exists(account: account) ? .stored : .absent)
        saved = presence == .stored
        if presence == .unreadable {
            status = .failure(Self.readFailed)   // never "no key" when the keychain didn't answer
        } else if status == .failure(Self.readFailed) {
            status = .idle
        }
    }

    /// Saves the typed key, if any. Returns false only when there is a typed key that could not
    /// be kept (wrong format, or the Keychain refused), so a caller can stay on the page. An empty
    /// draft returns true. The check against Anthropic then runs in the background.
    @discardableResult
    public func commit() -> Bool {
        let key = trimmedDraft
        guard !key.isEmpty else { return true }
        guard APIKeyChecker.looksLikeKey(key) else {
            status = .checked(.badFormat)
            return false
        }
        do {
            try secrets.write(key, account: KeychainStore.anthropicAPIKeyAccount)
        } catch {
            status = .failure(Self.saveFailed)
            return false
        }
        draft = ""
        saved = true
        verify()
        return true
    }

    /// Checks the saved key with Anthropic in the background.
    public func verify() {
        checkTask?.cancel()
        checkTask = Task { await runCheck() }
    }

    /// The check itself, awaitable for tests.
    public func runCheck() async {
        guard let key = (try? secrets.read(account: KeychainStore.anthropicAPIKeyAccount)) ?? nil,
              !key.isEmpty else {
            status = .idle
            return
        }
        status = .checking
        let result = await checker.check(key)
        if Task.isCancelled { return }
        status = .checked(result)
    }

    public func remove() {
        checkTask?.cancel()
        checkTask = nil
        do {
            try secrets.delete(account: KeychainStore.anthropicAPIKeyAccount)
            saved = false
            status = .idle
        } catch {
            status = .failure(Self.removeFailed)
        }
    }

    /// Stops a running check and leaves "Checking…" instead of stranding it on screen.
    public func cancelChecks() {
        checkTask?.cancel()
        checkTask = nil
        if status == .checking { status = .idle }
    }
}
