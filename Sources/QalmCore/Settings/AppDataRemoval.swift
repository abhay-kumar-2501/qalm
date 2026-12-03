import Foundation

/// "Remove All qalm Data": deletes qalm's own folder and its own Keychain item. Never touches
/// anything that belongs to another app.
public enum AppDataRemoval {
    public enum Failure: Error, Equatable { case unsafeFolder }

    /// `directory` must be a folder named `qalm`, so a wrong path can never delete anything else.
    @discardableResult
    public static func removeAll(directory: URL, secrets: any SecretStoring,
                                 accounts: [String] = [KeychainStore.anthropicAPIKeyAccount]) throws -> Bool {
        guard directory.lastPathComponent == "qalm", directory.pathComponents.count > 2 else {
            throw Failure.unsafeFolder
        }
        var allGone = true
        for account in accounts {
            do { try secrets.delete(account: account) } catch { allGone = false }
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
        return allGone
    }
}
