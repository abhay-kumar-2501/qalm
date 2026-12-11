import AppKit
import Foundation

/// Settings persisted as one JSON object at `~/Library/Application Support/qalm/settings.json`.
/// No `UserDefaults`. Writes are atomic and debounced by 500 ms; the encoding and the file write
/// happen off the main thread, on one serial queue, so saves land in the order they were made.
/// `flush()` writes immediately (and waits for it) and runs automatically when the app terminates.
@MainActor public final class SettingsStore: SettingsStoring {
    /// `~/Library/Application Support/qalm`
    public nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qalm", isDirectory: true)
    }

    public let fileURL: URL
    private let log: Log
    private let debounce: Duration
    private var values: [String: JSONValue] = [:]
    /// Decoded values keyed by setting name, so `get` does not re-decode on every call.
    private var cache: [String: any Sendable] = [:]
    private var observers: [String: ObserverList<() -> Void>] = [:]
    private var saveTask: Task<Void, Never>?
    /// Every write runs here, one at a time, in order.
    private let writeQueue = DispatchQueue(label: "dev.qalm.settings.write", qos: .utility)
    private var terminationObserver: (any NSObjectProtocol)?
    /// Keys already reported as having an unexpected type, so a bad value logs once, not on every read.
    private var reportedBadKeys: Set<String> = []
    /// How many "unexpected type" lines were logged (tests).
    private(set) var unexpectedTypeLogCount = 0
    private let clock: () -> Date
    private let moveFile: (URL, URL) throws -> Void
    private let readFile: (URL) throws -> Data
    /// Writes the encoded settings. Runs on the write queue (never the main thread).
    private let writeFile: @Sendable (Data, URL) throws -> Void
    /// `settings.json` was there when this store opened (damaged, unreadable or not). The
    /// launch-time answer to "is this an existing install?": a damaged file is moved aside while
    /// the store opens, so checking the disk afterwards would wrongly say "new".
    public let fileExistedAtLaunch: Bool
    /// `settings.json` could not be kept safe (it can't be read, or it is damaged and could not be
    /// moved aside), so nothing is written over it this launch. Changes stay in memory only.
    public private(set) var writesBlocked = false
    /// `settings.json` is there but could not be read at all (permissions, a disk error).
    public private(set) var isUnreadable = false
    /// Called once, the first time writing `settings.json` fails this launch (the shell shows a
    /// notice). Set after a failure, it is called at once.
    public var onSaveFailure: (@MainActor () -> Void)? {
        didSet { reportSaveFailureIfNeeded() }
    }
    private var saveFailed = false
    private var saveFailureReported = false
    /// The most damaged-settings backups kept next to `settings.json`.
    public static let maxBackups = 3
    /// Set when this launch found `settings.json` damaged: the backup it was moved to.
    public private(set) var damagedBackup: URL?
    /// How many settings were still readable in the damaged file and kept (this launch).
    public private(set) var recoveredKeyCount = 0

    /// Uses `<directory>/settings.json`.
    public convenience init(directory: URL = SettingsStore.defaultDirectory, log: Log = Log()) {
        self.init(fileURL: directory.appendingPathComponent("settings.json"), log: log)
    }

    public init(fileURL: URL, log: Log = Log(), debounce: Duration = .milliseconds(500),
                clock: @escaping () -> Date = Date.init,
                moveFile: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
                readFile: @escaping (URL) throws -> Data = { try Data(contentsOf: $0) },
                writeFile: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        RealDirectoryTrap.trapIfTestTouchesRealDirectory(fileURL.deletingLastPathComponent())
        self.moveFile = moveFile
        self.readFile = readFile
        self.writeFile = writeFile
        self.fileExistedAtLaunch = FileManager.default.fileExists(atPath: fileURL.path)
        self.fileURL = fileURL
        self.log = log
        self.debounce = debounce
        self.clock = clock
        load()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    // MARK: SettingsStoring

    public func get<V>(_ key: SettingKey<V>) -> V {
        // Two steps: `cache[name] as? V` would succeed with nil for an absent entry when V is Optional.
        if let entry = cache[key.name], let cached = entry as? V { return cached }
        guard let raw = values[key.name] else { return key.defaultValue }
        do {
            let value = try raw.decode(as: V.self)
            cache[key.name] = value
            return value
        } catch {
            if reportedBadKeys.insert(key.name).inserted {
                unexpectedTypeLogCount += 1
                log.error("Setting \(public: key.name) has an unexpected type; using the default", category: "settings")
            }
            return key.defaultValue
        }
    }

    public func set<V>(_ key: SettingKey<V>, _ value: V) {
        // Unchanged (including "default, never set"). A stored value that can't be read is never
        // "unchanged", so setting the default replaces it.
        if storedValue(key) == value { return }
        do {
            values[key.name] = try JSONValue.from(value)
        } catch {
            log.error("Could not encode setting \(public: key.name)", category: "settings")
            return
        }
        cache[key.name] = value
        reportedBadKeys.remove(key.name)
        scheduleSave()
        observers[key.name]?.all.forEach { $0() }
    }

    /// What is stored under `key`: its default when nothing is, nil when the stored value can't
    /// be read as `V`.
    private func storedValue<V>(_ key: SettingKey<V>) -> V? {
        guard let raw = values[key.name] else { return key.defaultValue }
        if let entry = cache[key.name], let cached = entry as? V { return cached }
        do { return try raw.decode(as: V.self) } catch { return nil }
    }

    public func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        let list = observers[key.name] ?? {
            let l = ObserverList<() -> Void>()
            observers[key.name] = l
            return l
        }()
        return list.add { [weak self] in
            guard let self else { return }
            onChange(self.get(key))
        }
    }

    // MARK: Extras

    /// Removes a stored value so the key reads as its default again. Notifies observers.
    public func reset<V>(_ key: SettingKey<V>) {
        guard values.removeValue(forKey: key.name) != nil else { return }
        cache.removeValue(forKey: key.name)
        reportedBadKeys.remove(key.name)
        scheduleSave()
        observers[key.name]?.all.forEach { $0() }
    }

    /// Puts every setting back to its default, except the names in `keeping`. Notifies the
    /// observers of each key that changed, so features pick the defaults up at once.
    public func resetAll(keeping: Set<String> = []) {
        let names = values.keys.filter { !keeping.contains($0) }
        guard !names.isEmpty else { return }
        for name in names {
            values.removeValue(forKey: name)
            cache.removeValue(forKey: name)
            reportedBadKeys.remove(name)
        }
        scheduleSave()
        for name in names { observers[name]?.all.forEach { $0() } }
    }

    /// Drops everything without writing it, and cancels any pending write. For "Remove All qalm
    /// Data", so quitting afterwards does not put the file back.
    public func discardAllWithoutSaving() {
        saveTask?.cancel()
        saveTask = nil
        writeQueue.sync {}   // a write already handed to the queue lands before the caller removes the files
        values.removeAll()
        cache.removeAll()
    }

    /// Stops all file writing: a change not yet saved is written now, and a write already handed to the
    /// queue finishes. Call before deleting the settings folder, so no queued write can put
    /// `settings.json` back afterwards.
    public func quiesce() { flush() }

    /// The stored value under `name`, whatever its type (for migrations of renamed keys).
    func rawValue(_ name: String) -> JSONValue? { values[name] }

    /// Drops the stored value under `name` without notifying observers (for migrations of renamed keys).
    func removeRaw(_ name: String) {
        guard values.removeValue(forKey: name) != nil else { return }
        cache.removeValue(forKey: name)
        reportedBadKeys.remove(name)
        scheduleSave()
    }

    /// Writes pending changes now. Does nothing when nothing changed, so quitting qalm without
    /// touching a setting creates no file.
    public func flush() {
        guard let task = saveTask else {
            writeQueue.sync {}   // a write already on its way finishes before quitting
            return
        }
        task.cancel()
        saveTask = nil
        save(waiting: true)
    }

    public var hasPendingWrite: Bool { saveTask != nil }

    /// Waits until the pending debounced write (if any) has run. For tests: deterministic
    /// regardless of scheduler load, unlike sleeping for longer than the debounce.
    func waitForPendingWrite() async {
        while let task = saveTask {
            await task.value
            if saveTask == task { return }   // cancelled task left behind; a later set replaced it
        }
        // The task only hands the write to the queue: wait for the file to be written.
        await withCheckedContinuation { continuation in writeQueue.async { continuation.resume() } }
    }

    // MARK: Persistence

    private func load() {
        let data: Data
        do {
            data = try readFile(fileURL)
        } catch {
            guard !Self.isMissingFile(error) else { return }   // first launch: nothing to keep
            // The file is there but can't be read. Treating it as "no file" would let the first
            // change write defaults over every real setting, so it is left alone this launch.
            log.error("settings.json exists but can't be read; using defaults and not writing it: \(error.localizedDescription)", category: "settings")
            isUnreadable = true
            writesBlocked = true
            return
        }
        do {
            values = try JSONDecoder().decode([String: JSONValue].self, from: data)
        } catch {
            log.error("settings.json is unreadable; keeping the readable settings and a backup", category: "settings")
            // Keep the damaged file for inspection instead of silently overwriting it, and keep
            // every setting that can still be read.
            let backup = moveDamagedFileAside()
            damagedBackup = backup
            // Never write over a damaged file that could not be kept.
            if backup == nil { writesBlocked = true }
            values = Self.salvage(data)
            recoveredKeyCount = values.count
            if !values.isEmpty && !writesBlocked { scheduleSave() }
        }
    }

    /// True for "there is no such file", the only read error that means a first launch. Any other
    /// (no permission, a disk error) means a file may be there that must not be written over.
    static func isMissingFile(_ error: any Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) || ns.code == Int(ENOTDIR) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isMissingFile(underlying) }
        return false
    }

    // MARK: Damaged file

    private static let backupPrefix = "settings.corrupt"
    private static let legacyBackupName = "settings.corrupt.json"

    private var directory: URL { fileURL.deletingLastPathComponent() }

    /// The damaged-settings backups next to `settings.json`, oldest first.
    public static func backups(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(backupPrefix) && $0.hasSuffix(".json") }
            // The one-name backup of earlier versions counts as the oldest.
            .sorted { ($0 == legacyBackupName ? "" : $0) < ($1 == legacyBackupName ? "" : $1) }
            .map { directory.appendingPathComponent($0) }
    }

    /// A backup exists: qalm ran here before, so this is not a first launch.
    public var hasBackup: Bool { !Self.backups(in: directory).isEmpty }

    /// A backup from the last `days` days (by the time in its name; the one-name backup of
    /// earlier versions by its file date).
    public func hasRecentBackup(withinDays days: Int = 30) -> Bool {
        let cutoff = clock().addingTimeInterval(-Double(days) * 86_400)
        return Self.backups(in: directory).contains { (Self.backupDate($0) ?? .distantPast) >= cutoff }
    }

    static func backupDate(_ url: URL) -> Date? {
        let name = url.lastPathComponent
        let pattern = #"settings\.corrupt-(\d{8}T\d{6}Z)"#
        if let range = name.range(of: pattern, options: .regularExpression) {
            let stamp = String(name[range]).dropFirst("settings.corrupt-".count)
            return Self.stampFormatter.date(from: String(stamp))
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    /// Moves the damaged file to `settings.corrupt-<timestamp>.json` and deletes the oldest
    /// backups beyond `maxBackups`. Returns the new location (nil if the move failed).
    private func moveDamagedFileAside() -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: clock())
        var n = 1
        var target = directory.appendingPathComponent(String(format: "\(Self.backupPrefix)-\(stamp)-%02d.json", n))
        while FileManager.default.fileExists(atPath: target.path) {
            n += 1
            target = directory.appendingPathComponent(String(format: "\(Self.backupPrefix)-\(stamp)-%02d.json", n))
        }
        var moved: URL?
        do {
            try moveFile(fileURL, target)
            moved = target
        } catch {
            log.error("Could not move the damaged settings.json aside", category: "settings")
        }
        let all = Self.backups(in: directory)
        for old in all.dropLast(Self.maxBackups) { try? FileManager.default.removeItem(at: old) }
        return moved
    }

    /// The top-level `"name": value` pairs of `data` that can be read before the damage, in order.
    /// Reads a possibly truncated or garbled object entry by entry and stops at the first entry
    /// that is not complete JSON. Returns nothing when `data` is not an object at all.
    static func salvage(_ data: Data) -> [String: JSONValue] {
        let bytes = [UInt8](data)
        var i = 0
        var out: [String: JSONValue] = [:]
        func skipSpace() { while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 } }
        /// The end index (exclusive) of the JSON value starting at `i`, or nil when it is cut off.
        func valueEnd(from start: Int) -> Int? {
            var j = start
            var depth = 0
            var inString = false
            var escaped = false
            while j < bytes.count {
                let c = bytes[j]
                if inString {
                    if escaped { escaped = false } else if c == 0x5C { escaped = true } else if c == 0x22 {
                        inString = false
                        if depth == 0 { return j + 1 }
                    }
                } else {
                    switch c {
                    case 0x22: inString = true
                    case 0x7B, 0x5B: depth += 1
                    case 0x7D, 0x5D:
                        if depth == 0 { return j > start ? j : nil }
                        depth -= 1
                        if depth == 0 { return j + 1 }
                    case 0x2C where depth == 0: return j > start ? j : nil
                    default: break
                    }
                }
                j += 1
            }
            // The data ended: a string or container is cut off, and a number, true, false or null
            // with nothing after it may be cut off too.
            return nil
        }
        skipSpace()
        guard i < bytes.count, bytes[i] == 0x7B else { return [:] }
        i += 1
        while true {
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x22, let keyEnd = valueEnd(from: i),
                  let key = try? JSONDecoder().decode(String.self, from: Data(bytes[i..<keyEnd])) else { break }
            i = keyEnd
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x3A else { break }
            i += 1
            skipSpace()
            guard let end = valueEnd(from: i),
                  let value = try? JSONDecoder().decode(JSONValue.self, from: Data(bytes[i..<end])) else { break }
            out[key] = value
            i = end
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x2C else { break }
            i += 1
        }
        return out
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = debounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.saveTask = nil
            self?.save()
        }
    }

    /// Writes `values` to disk on `writeQueue`. `waiting` (a flush) returns only when the file is
    /// written; otherwise the write runs in the background.
    private func save(waiting: Bool = false) {
        guard !writesBlocked else {
            log.error("Not writing settings.json: the damaged file could not be kept", category: "settings")
            return
        }
        let dir = fileURL.deletingLastPathComponent()
        RealDirectoryTrap.trapIfTestTouchesRealDirectory(dir)
        let snapshot = values, url = fileURL, log = self.log, writeFile = self.writeFile
        if waiting {
            if !writeQueue.sync(execute: { Self.write(snapshot, to: url, log: log, writeFile) }) { writeFailed() }
        } else {
            writeQueue.async { [weak self] in
                guard !Self.write(snapshot, to: url, log: log, writeFile) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.writeFailed() } }
            }
        }
    }

    private func writeFailed() {
        saveFailed = true
        reportSaveFailureIfNeeded()
    }

    /// Encodes and writes atomically. False (and logged) when it failed.
    private nonisolated static func write(_ values: [String: JSONValue], to url: URL, log: Log,
                                          _ writeFile: @Sendable (Data, URL) throws -> Void) -> Bool {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try writeFile(try encoder.encode(values), url)
            return true
        } catch {
            log.error("Could not write settings.json: \(error.localizedDescription)", category: "settings")
            return false
        }
    }

    private func reportSaveFailureIfNeeded() {
        guard saveFailed, !saveFailureReported, let onSaveFailure else { return }
        saveFailureReported = true
        onSaveFailure()
    }
}

/// The notices for a settings file qalm can't read or save, so changes never vanish silently.
public enum SettingsFileNotice {
    public static let blockedID = "settings.notSaved"
    public static let saveFailedID = "settings.saveFailed"
    public static let blockedMessage = "qalm couldn't read its settings file, so it's using default settings. Changes you make now won't be saved. The file hasn't been changed."
    public static let saveFailedMessage = "qalm couldn't save your settings, so recent changes may be lost when it quits. Check that your Mac has free disk space."

    /// The file is there but qalm won't write it this launch (`SettingsStore.writesBlocked`).
    /// `reveal` shows the file in Finder.
    @MainActor public static func blocked(file: URL, reveal: @escaping @MainActor @Sendable (URL) -> Void) -> Notice {
        Notice(id: blockedID, title: "Settings not loaded", message: blockedMessage, symbol: "exclamationmark.triangle",
               actions: [Notice.Action(id: "settings.revealFile", title: "Show in Finder", role: .primary) { reveal(file) }])
    }

    /// Writing `settings.json` failed (`SettingsStore.onSaveFailure`).
    @MainActor public static func saveFailed() -> Notice {
        Notice(id: saveFailedID, title: "Settings not saved", message: saveFailedMessage, symbol: "exclamationmark.triangle")
    }
}
