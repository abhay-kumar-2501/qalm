import Foundation
import QalmCore
import Synchronization

/// The per-task audit log (10A.5 Audit): `<tasks>/<id>/log.jsonl` with the instruction, the
/// plan, every tool call (arguments and truncated results), every classification, every
/// confirmation (what was shown, the answer, when), usage, cost and errors, plus screenshots as
/// files beside it when `savesScreenshots` (Settings, off by default). Local only, owner-only
/// (folder 0700, files 0600) and kept out of backups. Text passes through the credential filter
/// first, so nothing from a secure field or a verification code is written.
public final class AuditLog: Sendable {
    /// Results longer than this are truncated in the log.
    public static let maxResultCharacters = 4_000

    public let directory: URL
    /// Screenshots are written only when the user turned on screenshot evidence (M4 stopgap).
    public let savesScreenshots: Bool
    private let lock = Mutex(())
    private let now: @Sendable () -> Date

    public init(directory: URL, savesScreenshots: Bool = false, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.savesScreenshots = savesScreenshots
        self.now = now
        // A log from an older build may be wider than owner-only: tighten it on open.
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: fileURL.path)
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
                try? fm.ensurePrivateDirectory(at: directory, excludeFromBackup: true)
                fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: Int16(0o600))])
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    /// Saves a screenshot beside the log (0600) and returns its file name; with screenshot
    /// evidence off, writes nothing and says so instead.
    @discardableResult
    public func saveScreenshot(_ jpeg: Data, index: Int) -> String {
        guard savesScreenshots else { return "not saved (screenshot evidence is off)" }
        let name = String(format: "screenshot-%02d.jpg", index)
        lock.withLock { _ in
            try? FileManager.default.ensurePrivateDirectory(at: directory, excludeFromBackup: true)
            try? AtomicFile.write(jpeg, to: directory.appendingPathComponent(name))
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

    static func truncated(_ text: String, limit: Int = maxResultCharacters) -> String {
        text.count > limit ? String(text.prefix(limit)) + "\u{2026} [truncated]" : text
    }

    static func redacted(_ value: JSON) -> JSON {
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
    /// Removes an expired task folder (M2: really deleted, never parked in the Trash). Default:
    /// `TaskFolderRemoval.remove`, the one deletion the isolation rules allow, which only takes a
    /// task-named folder directly inside `root`. Injected in tests.
    public var remove: @Sendable (URL) throws -> Void
    /// Called after each checkpoint write and at each write-ahead point of the journal (PRD 4.9),
    /// with the point's name. Nil in the app; tests copy the disk there to simulate a crash.
    public var writeProbe: (@Sendable (String) -> Void)?

    public init(root: URL, remove: (@Sendable (URL) throws -> Void)? = nil,
                writeProbe: (@Sendable (String) -> Void)? = nil) {
        self.root = root
        self.remove = remove ?? { try TaskFolderRemoval.remove($0, root: root) }
        self.writeProbe = writeProbe
    }

    /// `~/Library/Application Support/qalm/Autopilot/tasks`.
    public static func root(in settingsDirectory: URL) -> URL {
        settingsDirectory.appendingPathComponent("Autopilot/tasks", isDirectory: true)
    }

    public func log(for id: TaskID, savesScreenshots: Bool = false, now: @escaping @Sendable () -> Date = Date.init) -> AuditLog {
        try? FileManager.default.ensurePrivateDirectory(at: root, excludeFromBackup: true)
        return AuditLog(directory: root.appendingPathComponent(id.rawValue, isDirectory: true), savesScreenshots: savesScreenshots, now: now)
    }

    public func journalURL(for id: TaskID) -> URL {
        root.appendingPathComponent(id.rawValue, isDirectory: true).appendingPathComponent("journal.jsonl")
    }

    /// Marks every v2 log (no `task.json`) without a `finished` record as interrupted (a quit or
    /// crash during a task: 10A.4 Lifecycle). Such folders are history, not resumable (PRD 4.9).
    /// Returns the IDs it marked.
    @discardableResult
    public func markUnfinishedAsInterrupted(now: Date = Date(), isLive: @Sendable (String) -> Bool = { _ in false }) -> [String] {
        var marked: [String] = []
        for dir in taskDirectories() where !isLive(dir.lastPathComponent) {
            // A v3 folder (task.json) is settled by the engine's restore, which offers Resume.
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("task.json").path) { continue }
            let log = AuditLog(directory: dir, now: { now })
            let records = log.records()
            guard !records.isEmpty, !records.contains(where: { $0["type"]?.stringValue == "finished" }) else { continue }
            // Marking a crashed task must not start a fresh retention window: put the dates back.
            let fm = FileManager.default
            let dates = [dir, log.fileURL].map { ($0, (try? fm.attributesOfItem(atPath: $0.path)[.modificationDate]) as? Date) }
            log.write("finished", ["outcome": "interrupted", "reason": "qalm quit during the task"])
            for case let (url, date?) in dates { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
            marked.append(dir.lastPathComponent)
        }
        return marked
    }

    /// What `prune` keeps: logs younger than `maxAge`, and at most `maxBytes` in all.
    public struct Retention: Sendable, Equatable {
        public var maxAge: TimeInterval
        public var maxBytes: Int64

        public init(maxAge: TimeInterval = AuditStore.maxAge, maxBytes: Int64 = AuditStore.maxBytes) {
            self.maxAge = maxAge
            self.maxBytes = maxBytes
        }

        /// From Settings > Autopilot > Logs (`autopilot.log.retentionDays`, `autopilot.log.maxMB`).
        public init(days: Int, megabytes: Int) {
            self.init(maxAge: TimeInterval(max(1, days)) * 24 * 3600, maxBytes: Int64(max(1, megabytes)) * 1024 * 1024)
        }
    }

    /// Deletes task logs older than `retention.maxAge`, then the oldest until the folder is under
    /// `retention.maxBytes` (through `remove`: expired logs are gone, not in the Trash). A log's
    /// age is the newer of its folder's and its `log.jsonl`'s modification dates. A folder in
    /// `keep`, or one `isLive` names when its turn comes, is never pruned (a task running or
    /// queued). Blocking file I/O: call it off the main actor. Returns the names it removed.
    @discardableResult
    public func prune(now: Date = Date(), keep: Set<String> = [], retention: Retention = Retention(),
                      isLive: @Sendable (String) -> Bool = { _ in false }) -> [String] {
        let fm = FileManager.default
        var dirs = taskDirectories().compactMap { dir -> (URL, Date, Int64)? in
            guard !keep.contains(dir.lastPathComponent) else { return nil }
            return (dir, lastModified(dir), size(of: dir, fm: fm))
        }.sorted { $0.1 < $1.1 }
        var total = dirs.reduce(Int64(0)) { $0 + $1.2 } + keep.reduce(Int64(0)) { $0 + size(of: root.appendingPathComponent($1), fm: fm) }
        var trashed: [String] = []
        while let (dir, date, bytes) = dirs.first, now.timeIntervalSince(date) > retention.maxAge || total > retention.maxBytes {
            dirs.removeFirst()
            // A log that stays (live, or its removal was refused) no longer counts against the size
            // limit in this pass, so newer logs are not removed to make up for it.
            total -= bytes
            guard !isLive(dir.lastPathComponent) else { continue }
            do {
                try remove(dir)
                trashed.append(dir.lastPathComponent)
            } catch {
                continue                             // left in place; the next pass tries again
            }
        }
        return trashed
    }

    private func lastModified(_ dir: URL) -> Date {
        let folder = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let log = (try? dir.appendingPathComponent("log.jsonl").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return max(folder, log)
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
