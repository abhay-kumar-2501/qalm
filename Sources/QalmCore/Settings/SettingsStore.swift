import AppKit
import Foundation

/// Settings persisted as one JSON object at `~/Library/Application Support/qalm/settings.json`.
/// No `UserDefaults`. Writes are atomic and debounced by 500 ms; `flush()` writes immediately
/// and runs automatically when the app terminates.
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
    private var terminationObserver: (any NSObjectProtocol)?
    /// Keys already reported as having an unexpected type, so a bad value logs once, not on every read.
    private var reportedBadKeys: Set<String> = []
    /// How many "unexpected type" lines were logged (tests).
    private(set) var unexpectedTypeLogCount = 0

    /// Uses `<directory>/settings.json`.
    public convenience init(directory: URL = SettingsStore.defaultDirectory, log: Log = Log()) {
        self.init(fileURL: directory.appendingPathComponent("settings.json"), log: log)
    }

    public init(fileURL: URL, log: Log = Log(), debounce: Duration = .milliseconds(500)) {
        self.fileURL = fileURL
        self.log = log
        self.debounce = debounce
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
        if get(key) == value { return }   // unchanged (including "default, never set")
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
        values.removeAll()
        cache.removeAll()
    }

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
        guard let task = saveTask else { return }
        task.cancel()
        saveTask = nil
        save()
    }

    public var hasPendingWrite: Bool { saveTask != nil }

    /// Waits until the pending debounced write (if any) has run. For tests: deterministic
    /// regardless of scheduler load, unlike sleeping for longer than the debounce.
    func waitForPendingWrite() async {
        while let task = saveTask {
            await task.value
            if saveTask == task { return }   // cancelled task left behind; a later set replaced it
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            values = try JSONDecoder().decode([String: JSONValue].self, from: data)
        } catch {
            log.error("settings.json is unreadable; starting from defaults", category: "settings")
            // Keep the damaged file for inspection instead of silently overwriting it.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
        }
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

    private func save() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(values)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            log.error("Could not write settings.json: \(error.localizedDescription)", category: "settings")
        }
    }
}
