import Foundation

/// "Remove All qalm Data": moves qalm's own folder (settings, history, snippets, scripts, window
/// layouts, automations and task logs) and qalm's temporary files to the Trash, and deletes its
/// own Keychain item. Nothing is ever hard-deleted: if the Trash is not available the folder is
/// moved to `qalm-removed-<time>` next to where it was. Never touches anything that belongs to another app.
public enum AppDataRemoval {
    public struct Outcome: Equatable, Sendable {
        /// qalm's folder is gone from its place (or never existed). Only then is it safe to forget settings in memory.
        public var folderRemoved: Bool
        public var temporaryRemoved: Bool
        public var keysNotRemoved: [String]
        /// qalm's login item could not be unregistered, so qalm may still open at login. Set by the caller.
        public var loginItemNotRemoved = false
        /// Where the folder went when the Trash could not be used (the `qalm-removed-…` folder).
        public var movedAsideTo: [URL] = []
        /// Set when removal was refused outright (a test process aimed at the real folder).
        public var refusal: RemovalError?
        public var isComplete: Bool { folderRemoved && temporaryRemoved && keysNotRemoved.isEmpty && !loginItemNotRemoved && refusal == nil }
    }

    public enum RemovalError: Error, Equatable, Sendable {
        /// A test process tried to remove the user's real qalm folder.
        case refusedInTestProcess
    }

    /// The word the user must type before "Remove All qalm Data" is allowed. Case and surrounding spaces don't matter.
    public static let confirmationWord = "remove"

    /// The button Return presses in the confirmation sheet. Never the destructive one.
    public enum SheetButton: Equatable, Sendable { case cancel, remove }
    public static let sheetDefaultButton: SheetButton = .cancel

    public static func confirmationMatches(_ typed: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == confirmationWord
    }

    /// The temporary folder the clipboard panel writes drag files into.
    public static var clipboardTemporaryFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("qalm-clipboard", isDirectory: true)
    }

    /// Moves `url` to the user's Trash.
    public static let trashItem: @Sendable (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// `directory` must be a folder named `qalm`, and each temporary folder one named `qalm-…`, so
    /// a wrong path can never be removed; anything else is refused and reported as not removed.
    /// The folder goes first; the caller clears in-memory settings only when `folderRemoved` is true.
    /// Refuses (returns `refusal`) when a test process aims it at the real qalm folder.
    public static func removeAll(directory: URL, secrets: any SecretStoring,
                                 temporaryFolders: [URL] = [clipboardTemporaryFolder],
                                 accounts: [String] = [KeychainStore.anthropicAPIKeyAccount],
                                 now: () -> Date = Date.init,
                                 trash: (URL) throws -> Void = AppDataRemoval.trashItem,
                                 move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) -> Outcome {
        if RealDirectoryTrap.isTestTouchingRealDirectory(directory) {
            return Outcome(folderRemoved: false, temporaryRemoved: false, keysNotRemoved: [], refusal: .refusedInTestProcess)
        }
        let fm = FileManager.default
        let stamp = timestamp(now())
        var movedAside: [URL] = []
        /// Trash first; if that fails, move it beside where it was. Throws only when both fail.
        func dispose(_ url: URL) throws {
            do { try trash(url) } catch {
                let name = url.lastPathComponent == "qalm" ? "qalm-removed-\(stamp)" : "qalm-removed-\(stamp)-\(url.lastPathComponent)"
                let destination = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
                try move(url, destination)
                movedAside.append(destination)
            }
        }
        var folderRemoved = false
        if directory.lastPathComponent == "qalm", directory.pathComponents.count > 2 {
            do {
                if fm.fileExists(atPath: directory.path) { try dispose(directory) }
                folderRemoved = true
            } catch {}
        }
        var temporaryRemoved = true
        for url in temporaryFolders {
            guard url.lastPathComponent.hasPrefix("qalm-"), url.pathComponents.count > 2 else { temporaryRemoved = false; continue }
            do { if fm.fileExists(atPath: url.path) { try dispose(url) } } catch { temporaryRemoved = false }
        }
        var failed: [String] = []
        for account in accounts {
            do { try secrets.delete(account: account) } catch { failed.append(account) }
        }
        var outcome = Outcome(folderRemoved: folderRemoved, temporaryRemoved: temporaryRemoved, keysNotRemoved: failed)
        outcome.movedAsideTo = movedAside
        return outcome
    }

    private static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}
