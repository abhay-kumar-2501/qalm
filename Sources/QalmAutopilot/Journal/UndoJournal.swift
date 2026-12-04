import Foundation
import QalmCore
import Synchronization

/// One task's undo journal (10A.5 Files, PRD 6.6). Tools record each reversible change; every
/// line is appended to `journal.jsonl` and fsynced before the call returns, so a quit in the
/// middle of a batch leaves a journal that matches the disk (10A.7 item 10).
///
/// Write-ahead (r3, PRD 4.9): `journaled(_:_:)` writes the inverse as `pending` before the effect
/// runs and marks it `applied` after. A crash in between leaves a pending entry; `reconcile`
/// settles it against the disk at resume (landed: applied; not landed: abandoned). Lines are
/// `{"seq", "phase", "entry"}`; a v2 line (a bare `UndoEntry`) reads as applied.
public final class UndoJournal: UndoJournaling {
    enum Phase: String, Codable { case pending, applied, abandoned }

    struct Line: Codable {
        var seq: Int
        var phase: Phase
        var entry: UndoEntry?
        /// A move to the Trash written ahead: `entry` holds the original and the Trash folder's
        /// predicted path until the applied line carries the real one.
        var trash: Bool?

        init(seq: Int, phase: Phase, entry: UndoEntry?, trash: Bool? = nil) {
            self.seq = seq
            self.phase = phase
            self.entry = entry
            self.trash = trash
        }
    }

    struct Item: Equatable {
        var seq: Int
        var entry: UndoEntry
        var applied: Bool
        var trash = false
    }

    private let state = Mutex<(items: [Item], next: Int)>(([], 0))
    /// L11: the folders Undo may touch, re-checked before every entry is undone (the journal
    /// on disk is not trusted). Nil (in-memory journals in tests) checks nothing.
    private let scope = Mutex<(scope: AutopilotScope, trashRoot: TrashRootResolver)?>(nil)

    /// The Trash folder an item would go to (`~/.Trash`, or a volume's `.Trashes/<uid>`).
    public typealias TrashRootResolver = @Sendable (URL) throws -> URL
    public static let liveTrashRoot: TrashRootResolver = { url in
        try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
    }
    private let fileURL: URL?
    /// Called at each write-ahead point (tests copy the disk there to simulate a crash).
    private let probe: (@Sendable (String) -> Void)?

    /// `fileURL` nil keeps the journal in memory only.
    public init(fileURL: URL?, probe: (@Sendable (String) -> Void)? = nil) {
        self.fileURL = fileURL
        self.probe = probe
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            let loaded = Self.parse(data)
            state.withLock { $0 = (loaded, (loaded.map(\.seq).max() ?? -1) + 1) }
        }
    }

    /// Reads journal lines; a torn last line (a crash mid-append) is ignored.
    static func parse(_ data: Data) -> [Item] {
        var items: [Item] = []
        var next = 0
        let decoder = JSONDecoder()
        for raw in data.split(separator: UInt8(ascii: "\n")) {
            let bytes = Data(raw)
            if let line = try? decoder.decode(Line.self, from: bytes) {
                next = max(next, line.seq + 1)
                switch line.phase {
                case .pending:
                    if let entry = line.entry { items.append(Item(seq: line.seq, entry: entry, applied: false, trash: line.trash ?? false)) }
                case .applied:
                    if let i = items.firstIndex(where: { $0.seq == line.seq }) {
                        items[i].applied = true
                        if let entry = line.entry { items[i].entry = entry }
                    } else if let entry = line.entry {
                        items.append(Item(seq: line.seq, entry: entry, applied: true, trash: line.trash ?? false))
                    }
                case .abandoned:
                    items.removeAll { $0.seq == line.seq }
                }
            } else if let entry = try? decoder.decode(UndoEntry.self, from: bytes) {
                items.append(Item(seq: next, entry: entry, applied: true))
                next += 1
            }
        }
        return items
    }

    public func record(_ entry: UndoEntry) {
        state.withLock { s in
            let seq = s.next
            s.next += 1
            s.items.append(Item(seq: seq, entry: entry, applied: true))
            write(Line(seq: seq, phase: .applied, entry: entry))
        }
    }

    public func journaled<T>(_ entry: UndoEntry, _ effect: () throws -> T) rethrows -> T {
        let seq = begin(entry)
        do {
            let result = try effect()
            probe?("journal.effected")
            settle(seq, .applied)
            probe?("journal.applied")
            return result
        } catch {
            settle(seq, .abandoned)
            throw error
        }
    }

    public func journaledAsync<T>(_ entry: UndoEntry, _ effect: () async throws -> T) async rethrows -> T {
        let seq = begin(entry)
        do {
            let result = try await effect()
            probe?("journal.effected")
            settle(seq, .applied)
            probe?("journal.applied")
            return result
        } catch {
            settle(seq, .abandoned)
            throw error
        }
    }

    public func journaledTrash(_ original: URL, trashDirectory: URL?, _ effect: () throws -> URL) rethrows -> URL {
        let predicted = trashDirectory?.appendingPathComponent(original.lastPathComponent) ?? original
        let seq = begin(.moved(from: original, to: predicted), trash: true)
        do {
            let destination = try effect()
            probe?("journal.effected")
            settle(seq, .applied, entry: .moved(from: original, to: destination))
            probe?("journal.applied")
            return destination
        } catch {
            settle(seq, .abandoned)
            throw error
        }
    }

    private func begin(_ entry: UndoEntry, trash: Bool = false) -> Int {
        let seq = state.withLock { s -> Int in
            let seq = s.next
            s.next += 1
            s.items.append(Item(seq: seq, entry: entry, applied: false, trash: trash))
            write(Line(seq: seq, phase: .pending, entry: entry, trash: trash ? true : nil))
            return seq
        }
        probe?("journal.pending")
        return seq
    }

    private func settle(_ seq: Int, _ phase: Phase, entry: UndoEntry? = nil) {
        state.withLock { s in
            guard let i = s.items.firstIndex(where: { $0.seq == seq }) else { return }
            if phase == .applied {
                s.items[i].applied = true
                if let entry { s.items[i].entry = entry }
            } else {
                s.items.remove(at: i)
            }
            write(Line(seq: seq, phase: phase, entry: entry))
        }
    }

    /// Entries, oldest first. A pending entry (its effect may have run) counts.
    public var entries: [UndoEntry] { state.withLock { $0.items.map(\.entry) } }
    public var isEmpty: Bool { state.withLock { $0.items.isEmpty } }
    /// Entries written ahead whose effect was never marked applied (a crash in between).
    public var pending: [UndoEntry] { state.withLock { $0.items.filter { !$0.applied }.map(\.entry) } }

    /// Settles pending entries after a crash (PRD 4.9 rule 6): `landed` says whether the effect is
    /// on disk (true: applied; false: abandoned; nil: unknown, kept so Undo still tries it).
    /// Returns how many were settled.
    @discardableResult
    public func reconcile(_ landed: (UndoEntry) -> Bool? = UndoJournal.fileEffectLanded) -> Int {
        let open = state.withLock { $0.items.filter { !$0.applied } }
        var settled = 0
        for item in open {
            if item.trash, case .moved(let original, let predicted) = item.entry {
                // Original still there: the move never ran. Gone, and in the Trash: it landed.
                if FileManager.default.fileExists(atPath: original.path) {
                    settle(item.seq, .abandoned)
                } else if original != predicted,
                          let found = Self.trashed(original.lastPathComponent, in: predicted.deletingLastPathComponent()) {
                    settle(item.seq, .applied, entry: .moved(from: original, to: found))
                } else {
                    continue
                }
                settled += 1
                continue
            }
            guard let did = landed(item.entry) else { continue }
            settle(item.seq, did ? .applied : .abandoned)
            settled += 1
        }
        return settled
    }

    /// The item named `name` in a Trash folder, or the newest one the Trash renamed from it
    /// (`name 2.ext`, `name 10.31.22.ext`).
    static func trashed(_ name: String, in folder: URL) -> URL? {
        let fm = FileManager.default
        let exact = folder.appendingPathComponent(name)
        if fm.fileExists(atPath: exact.path) { return exact }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let candidates = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(base + " ") && $0.pathExtension == ext }
        let newest = candidates.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        return newest.map { folder.appendingPathComponent($0.lastPathComponent) }
    }

    /// Whether a file entry's effect is on disk: a move or rename landed when the item is at its
    /// destination and gone from its source; a creation when the item exists.
    public static func fileEffectLanded(_ entry: UndoEntry) -> Bool? {
        let fm = FileManager.default
        switch entry {
        case .moved(let from, let to), .renamed(let from, let to):
            let atSource = fm.fileExists(atPath: from.path), atTarget = fm.fileExists(atPath: to.path)
            if atTarget && !atSource { return true }
            if atSource && !atTarget { return false }
            return nil
        case .created(let url), .downloaded(let url):
            return fm.fileExists(atPath: url.path)
        case .modifiedFile(_, let backup):
            return fm.fileExists(atPath: backup.path) ? nil : false
        default:
            return nil
        }
    }

    /// Sets the scope Undo re-checks paths against (L11), and how the real Trash is found.
    public func setScope(_ scope: AutopilotScope?, trashRoot: @escaping TrashRootResolver = UndoJournal.liveTrashRoot) {
        self.scope.withLock { $0 = scope.map { ($0, trashRoot) } }
    }

    /// Why an entry may not be undone, or nil. Every path its undo would touch must be inside the
    /// scope; the one exception is the Trash side of a move to the Trash (a journal line marked
    /// `trash`, inside the real Trash as `trashRoot` resolves it), where Undo puts the item back from.
    func refusal(_ item: Item) -> String? {
        guard let check = scope.withLock({ $0 }) else { return nil }
        let (scope, trashRoot) = check
        let paths: [URL]
        switch item.entry {
        case .moved(let from, let to), .renamed(let from, let to):
            paths = item.trash && Self.isInTrash(to, original: from, trashRoot: trashRoot) ? [from] : [from, to]
        case .created(let url), .downloaded(let url): paths = [url]
        default: paths = []
        }
        guard let outside = paths.first(where: { !scope.allows($0) }) else { return nil }
        return "Refused: \((outside.path as NSString).abbreviatingWithTildeInPath) is outside the folders a background task may use, so it was left as it is."
    }

    /// Whether `url`'s folder is the real Trash for `original`, or inside it (both standardized,
    /// symlinks resolved). Folder names count for nothing; a resolver that throws exempts nothing.
    static func isInTrash(_ url: URL, original: URL, trashRoot: TrashRootResolver) -> Bool {
        guard let root = try? trashRoot(original) else { return false }
        let folder = url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        return folder == rootPath || folder.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
    }

    /// One refusal line per entry whose paths are outside the scope (checked at resume, L11).
    /// Such entries stay in place (step offsets keep counting them) but Undo never performs them.
    public func refusals() -> [String] {
        state.withLock { $0.items }.compactMap(refusal)
    }

    /// Undoes every entry, newest first. Entries that were undone leave the journal; the rest
    /// stay, so Undo can be tried again. Returns one line per entry for the result card.
    public func undoAll(using performer: any UndoPerforming) async -> [UndoResult] {
        let snapshot = state.withLock { $0.items }
        var results: [UndoResult] = []
        var remaining: [Item] = []
        for item in snapshot.reversed() {
            let result: UndoResult
            if let why = refusal(item) { result = .failed(why) } else { result = await performer.undo(item.entry) }
            results.append(result)
            if case .undone = result { continue }
            remaining.insert(item, at: 0)
        }
        state.withLock { $0.items = remaining }
        rewrite(remaining)
        return results
    }

    /// Undoes the entries after the first `count`, newest first (step rollback, PRD 6.6): a
    /// retry then starts from the state before the step. Entries that could not be undone stay.
    public func undo(since count: Int, using performer: any UndoPerforming) async -> [UndoResult] {
        let snapshot = state.withLock { $0.items }
        guard snapshot.count > count else { return [] }
        var results: [UndoResult] = []
        var kept: [Item] = []
        for item in snapshot[count...].reversed() {
            let result: UndoResult
            if let why = refusal(item) { result = .failed(why) } else { result = await performer.undo(item.entry) }
            results.append(result)
            if case .undone = result { continue }
            kept.insert(item, at: 0)
        }
        // Entries recorded while the undo ran (none in practice) are kept after the rest.
        let remaining = state.withLock { s -> [Item] in
            let added = s.items.filter { item in !snapshot.contains { $0.seq == item.seq } }
            s.items = Array(snapshot[..<count]) + kept + added
            return s.items
        }
        rewrite(remaining)
        return results
    }

    private func rewrite(_ items: [Item]) {
        guard let fileURL else { return }
        var data = Data()
        for item in items {
            if let line = try? JSONEncoder().encode(Line(seq: item.seq, phase: item.applied ? .applied : .pending, entry: item.entry,
                                                         trash: item.trash ? true : nil)) {
                data.append(line)
                data.append(UInt8(ascii: "\n"))
            }
        }
        try? AtomicFile.write(data, to: fileURL)
    }

    private func write(_ line: Line) {
        guard let fileURL, var data = try? JSONEncoder().encode(line) else { return }
        data.append(UInt8(ascii: "\n"))
        AtomicFile.append(data, to: fileURL)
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
        case .createdNote: "Remove the note a background task created in Notes yourself."
        case .createdDraft: "Discard the draft a background task created in Mail yourself."
        case .other(let description, _): "Undo by hand: \(description)."
        case .createdEvent: "Remove the event a background task created in Calendar yourself."
        case .createdReminder, .createdReminderList: "Remove what a background task created in Reminders yourself."
        case .createdContact: "Remove the contact a background task created in Contacts yourself."
        case .modifiedFile(let original, let backup): "Put back \(original.lastPathComponent) from its copy at \(backup.path) yourself."
        case .modifiedEvent, .mailMoved, .mailFlagged: "Change it back yourself; a background task recorded what it was."
        case .wroteMemory(let path, _): "Restore the memory file \(path) yourself."
        case .createdJob: "Remove the job a background task created in Settings > Background tasks yourself."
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
