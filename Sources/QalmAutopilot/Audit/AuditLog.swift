import Foundation
import QalmCore
import Synchronization

/// The per-task audit log (10A.5 Audit): `<tasks>/<id>/log.jsonl` with the instruction, the
/// plan, every tool call (arguments and truncated results), every classification, every
/// confirmation (what was shown, the answer, when), usage, cost and errors, plus screenshots as
/// files beside it. Local only. Text passes through the credential filter first, so nothing
/// from a secure field or a verification code is written.
public final class AuditLog: Sendable {
    /// Results longer than this are truncated in the log.
    public static let maxResultCharacters = 4_000

    public let directory: URL
    private let lock = Mutex(())
    private let now: @Sendable () -> Date

    public init(directory: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    public var fileURL: URL { directory.appendingPathComponent("log.jsonl") }

    /// Appends one record: `{"t": ..., "type": ..., ...fields}`.
    public func write(_ type: String, _ fields: [String: JSON] = [:]) {
        var record = fields.mapValues(Self.redacted)
        record["type"] = .string(type)
        record["t"] = .string(ISO8601DateFormatter.string(from: now(), timeZone: .current,
                                                          formatOptions: [.withInternetDateTime, .withFractionalSeconds]))
        var line = JSON.object(record).encoded()
        line.append(UInt8(ascii: "\n"))
        lock.withLock { _ in
            let fm = FileManager.default
            if !fm.fileExists(atPath: fileURL.path) {
                try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
                fm.createFile(atPath: fileURL.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    /// Saves a screenshot beside the log and returns its file name.
    @discardableResult
    public func saveScreenshot(_ jpeg: Data, index: Int) -> String {
        let name = String(format: "screenshot-%02d.jpg", index)
        lock.withLock { _ in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? jpeg.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        return name
    }

    /// Every record, oldest first (for tests and the panel's step log).
    public func records() -> [[String: JSON]] {
        lock.withLock { _ in
            guard let data = try? Data(contentsOf: fileURL) else { return [] }
            return data.split(separator: UInt8(ascii: "\n")).compactMap { (try? JSON.parse(Data($0)))?.objectValue }
        }
    }

    static func truncated(_ text: String) -> String {
        text.count > maxResultCharacters ? String(text.prefix(maxResultCharacters)) + "\u{2026} [truncated]" : text
    }

    private static func redacted(_ value: JSON) -> JSON {
        switch value {
        case .string(let s): .string(CredentialFilter.redact(s))
        case .array(let a): .array(a.map(redacted))
        case .object(let o): .object(o.mapValues(redacted))
        default: value
        }
    }
}

/// The folder of task logs and its housekeeping.
public struct AuditStore: Sendable {
    /// 10A.5: kept 30 days or 200 MB, whichever comes first.
    public static let maxAge: TimeInterval = 30 * 24 * 3600
    public static let maxBytes: Int64 = 200 * 1024 * 1024

    public let root: URL
    /// Old logs leave by the Trash: the isolation rules forbid deleting from an Autopilot target.
    public var trash: @Sendable (URL) throws -> Void

    public init(root: URL = AuditStore.defaultRoot, trash: @escaping @Sendable (URL) throws -> Void = FileUndoPerformer.liveTrash) {
        self.root = root
        self.trash = trash
    }

    /// `~/Library/Application Support/qalm/Autopilot/tasks`.
    public static var defaultRoot: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("Autopilot/tasks", isDirectory: true)
    }

    public func log(for id: TaskID, now: @escaping @Sendable () -> Date = Date.init) -> AuditLog {
        AuditLog(directory: root.appendingPathComponent(id.rawValue, isDirectory: true), now: now)
    }

    public func journalURL(for id: TaskID) -> URL {
        root.appendingPathComponent(id.rawValue, isDirectory: true).appendingPathComponent("journal.jsonl")
    }

    /// Marks every log without a `finished` record as interrupted (a quit or crash during a
    /// task: 10A.4 Lifecycle). Nothing resumes. Returns the IDs it marked.
    @discardableResult
    public func markUnfinishedAsInterrupted(now: Date = Date()) -> [String] {
        var marked: [String] = []
        for dir in taskDirectories() {
            let log = AuditLog(directory: dir, now: { now })
            let records = log.records()
            guard !records.isEmpty, !records.contains(where: { $0["type"]?.stringValue == "finished" }) else { continue }
            log.write("finished", ["outcome": "interrupted", "reason": "qalm quit during the task"])
            marked.append(dir.lastPathComponent)
        }
        return marked
    }

    /// Moves logs older than 30 days, then the oldest until the folder is under 200 MB, to the
    /// Trash. `keep` is never pruned (the running task).
    public func prune(now: Date = Date(), keep: Set<String> = []) {
        let fm = FileManager.default
        var dirs = taskDirectories().compactMap { dir -> (URL, Date, Int64)? in
            guard !keep.contains(dir.lastPathComponent) else { return nil }
            let date = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (dir, date, size(of: dir, fm: fm))
        }.sorted { $0.1 < $1.1 }
        var total = dirs.reduce(Int64(0)) { $0 + $1.2 } + keep.reduce(Int64(0)) { $0 + size(of: root.appendingPathComponent($1), fm: fm) }
        while let (dir, date, bytes) = dirs.first, now.timeIntervalSince(date) > Self.maxAge || total > Self.maxBytes {
            try? trash(dir)
            total -= bytes
            dirs.removeFirst()
        }
    }

    func taskDirectories() -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func size(of dir: URL, fm: FileManager) -> Int64 {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
