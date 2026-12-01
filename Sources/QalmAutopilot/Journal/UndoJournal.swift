import Foundation
import QalmCore
import Synchronization

/// One task's undo journal (10A.5 Files). Tools record each reversible change as it happens;
/// every entry is appended to `journal.jsonl` before `record` returns, so a quit in the middle
/// of a batch leaves a journal that matches the disk (10A.7 item 10).
public final class UndoJournal: UndoJournaling {
    private let state = Mutex<[UndoEntry]>([])
    private let fileURL: URL?

    /// `fileURL` nil keeps the journal in memory only.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            let lines = data.split(separator: UInt8(ascii: "\n"))
            let entries = lines.compactMap { try? JSONDecoder().decode(UndoEntry.self, from: Data($0)) }
            state.withLock { $0 = entries }
        }
    }

    public func record(_ entry: UndoEntry) {
        state.withLock { entries in
            entries.append(entry)
            guard let fileURL, var line = try? JSONEncoder().encode(entry) else { return }
            line.append(UInt8(ascii: "\n"))
            Self.append(line, to: fileURL)
        }
    }

    /// Entries, oldest first.
    public var entries: [UndoEntry] { state.withLock { $0 } }
    public var isEmpty: Bool { state.withLock { $0.isEmpty } }

    /// Undoes every entry, newest first. Entries that were undone leave the journal; the rest
    /// stay, so Undo can be tried again. Returns one line per entry for the result card.
    public func undoAll(using performer: any UndoPerforming) async -> [UndoResult] {
        let snapshot = entries
        var results: [UndoResult] = []
        var remaining: [UndoEntry] = []
        for entry in snapshot.reversed() {
            let result = await performer.undo(entry)
            results.append(result)
            if case .undone = result { continue }
            remaining.insert(entry, at: 0)
        }
        state.withLock { $0 = remaining }
        if let fileURL {
            var data = Data()
            for entry in remaining {
                if let line = try? JSONEncoder().encode(entry) { data.append(line); data.append(UInt8(ascii: "\n")) }
            }
            try? data.write(to: fileURL, options: .atomic)
        }
        return results
    }

    /// Undoes the entries after the first `count`, newest first (step rollback, PRD 6.6): a
    /// retry then starts from the state before the step. Entries that could not be undone stay.
    public func undo(since count: Int, using performer: any UndoPerforming) async -> [UndoResult] {
        let snapshot = entries
        guard snapshot.count > count else { return [] }
        var results: [UndoResult] = []
        var kept: [UndoEntry] = []
        for entry in snapshot[count...].reversed() {
            let result = await performer.undo(entry)
            results.append(result)
            if case .undone = result { continue }
            kept.insert(entry, at: 0)
        }
        // Entries recorded while the undo ran (none in practice) are kept after the rest.
        let remaining = state.withLock { entries -> [UndoEntry] in
            let added = entries.count > snapshot.count ? Array(entries[snapshot.count...]) : []
            entries = Array(snapshot[..<count]) + kept + added
            return entries
        }
        if let fileURL {
            var data = Data()
            for entry in remaining {
                if let line = try? JSONEncoder().encode(entry) { data.append(line); data.append(UInt8(ascii: "\n")) }
            }
            try? data.write(to: fileURL, options: .atomic)
        }
        return results
    }

    private static func append(_ data: Data, to url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        try? handle.synchronize()
    }
}

public enum UndoResult: Sendable, Equatable {
    case undone(String)
    case failed(String)
    /// Cannot be undone automatically; the text says what to do.
    case manual(String)

    public var text: String {
        switch self {
        case .undone(let s), .failed(let s), .manual(let s): s
        }
    }
}

/// Undoes one journal entry.
public protocol UndoPerforming: Sendable {
    func undo(_ entry: UndoEntry) async -> UndoResult
}

/// Undoes file entries: moves and renames go back (never over an existing item: a clash gets a
/// numeric suffix), creations go to the Trash. Nothing is ever deleted. Other entries are passed
/// to `other`.
public struct FileUndoPerformer: UndoPerforming {
    /// Moves an item to the Trash. Injected so tests never touch the user's Trash.
    public var trash: @Sendable (URL) throws -> Void
    public var other: (any UndoPerforming)?

    public init(trash: @escaping @Sendable (URL) throws -> Void = FileUndoPerformer.liveTrash,
                other: (any UndoPerforming)? = nil) {
        self.trash = trash
        self.other = other
    }

    public static let liveTrash: @Sendable (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public func undo(_ entry: UndoEntry) async -> UndoResult {
        let fm = FileManager.default
        switch entry {
        case .moved(let from, let to), .renamed(let from, let to):
            guard fm.fileExists(atPath: to.path) else {
                return .failed("\(to.lastPathComponent) is no longer at \(abbreviate(to.deletingLastPathComponent())).")
            }
            let target = Self.freeURL(for: from)
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: to, to: target)
                return .undone("Put back \(target.lastPathComponent) in \(abbreviate(target.deletingLastPathComponent())).")
            } catch {
                return .failed("Could not put back \(to.lastPathComponent): \(error.localizedDescription)")
            }
        case .created(let url), .downloaded(let url):
            guard fm.fileExists(atPath: url.path) else { return .undone("\(url.lastPathComponent) is already gone.") }
            do {
                try trash(url)
                return .undone("Moved \(url.lastPathComponent) to the Trash.")
            } catch {
                return .failed("Could not move \(url.lastPathComponent) to the Trash: \(error.localizedDescription)")
            }
        default:
            if let other { return await other.undo(entry) }
            return .manual(Self.manualText(entry))
        }
    }

    static func manualText(_ entry: UndoEntry) -> String {
        switch entry {
        case .createdNote: "Remove the note Autopilot created in Notes yourself."
        case .createdDraft: "Discard the draft Autopilot created in Mail yourself."
        case .other(let description, _): "Undo by hand: \(description)."
        case .createdEvent: "Remove the event Autopilot created in Calendar yourself."
        case .createdReminder, .createdReminderList: "Remove what Autopilot created in Reminders yourself."
        case .createdContact: "Remove the contact Autopilot created in Contacts yourself."
        case .modifiedFile(let original, let backup): "Put back \(original.lastPathComponent) from its copy at \(backup.path) yourself."
        case .modifiedEvent, .mailMoved, .mailFlagged: "Change it back yourself; Autopilot recorded what it was."
        case .wroteMemory(let path, _): "Restore the memory file \(path) yourself."
        case .createdJob: "Remove the job Autopilot created in Settings > Autopilot yourself."
        default: "This change cannot be undone automatically."
        }
    }

    /// `url`, or `name 2.ext`, `name 3.ext` ... if something is already there.
    static func freeURL(for url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        for n in 2...9_999 {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return dir.appendingPathComponent("\(base) \(UUID().uuidString.prefix(6))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    private func abbreviate(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
}
