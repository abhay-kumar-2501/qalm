import Foundation

/// "Remove All qalm Data": deletes qalm's own folder (settings, history, snippets, scripts, window
/// layouts, automations and task logs), qalm's temporary files and its own Keychain item. Never
/// touches anything that belongs to another app.
public enum AppDataRemoval {
    public struct Outcome: Equatable, Sendable {
        /// qalm's folder is gone (or never existed). Only then is it safe to forget settings in memory.
        public var folderRemoved: Bool
        public var temporaryRemoved: Bool
        public var keysNotRemoved: [String]
        /// qalm's login item could not be unregistered, so qalm may still open at login. Set by the caller.
        public var loginItemNotRemoved = false
        public var isComplete: Bool { folderRemoved && temporaryRemoved && keysNotRemoved.isEmpty && !loginItemNotRemoved }
    }

    /// The temporary folder the clipboard panel writes drag files into.
    public static var clipboardTemporaryFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("qalm-clipboard", isDirectory: true)
    }

    /// `directory` must be a folder named `qalm`, and each temporary folder one named `qalm-…`, so
    /// a wrong path can never delete anything else; anything else is refused and reported as not removed.
    /// The folder goes first; the caller clears in-memory settings only when `folderRemoved` is true.
    public static func removeAll(directory: URL, secrets: any SecretStoring,
                                 temporaryFolders: [URL] = [clipboardTemporaryFolder],
                                 accounts: [String] = [KeychainStore.anthropicAPIKeyAccount],
                                 remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) -> Outcome {
        let fm = FileManager.default
        var folderRemoved = false
        if directory.lastPathComponent == "qalm", directory.pathComponents.count > 2 {
            do {
                if fm.fileExists(atPath: directory.path) { try remove(directory) }
                folderRemoved = true
            } catch {}
        }
        var temporaryRemoved = true
        for url in temporaryFolders {
            guard url.lastPathComponent.hasPrefix("qalm-"), url.pathComponents.count > 2 else { temporaryRemoved = false; continue }
            do { if fm.fileExists(atPath: url.path) { try remove(url) } } catch { temporaryRemoved = false }
        }
        var failed: [String] = []
        for account in accounts {
            do { try secrets.delete(account: account) } catch { failed.append(account) }
        }
        return Outcome(folderRemoved: folderRemoved, temporaryRemoved: temporaryRemoved, keysNotRemoved: failed)
    }
}
