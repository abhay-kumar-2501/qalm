import Foundation
import Synchronization

/// Crash-loop breaker for undocumented probes (spec 4.4).
///
/// A wrong private signature cannot be caught: it crashes. So before the first call into an
/// undocumented probe on an OS build where it has not yet succeeded, the entry becomes `inflight`
/// and the file is written and flushed; after the first successful `discover()` plus `sample()` it
/// becomes `ok:<build>`. At launch any entry still `inflight` means the last run died inside that
/// probe: it becomes `quarantined:<build>` and the probe stays off until the OS build changes or
/// the user clicks "Try again". The file is `sensors-quarantine.json` next to `settings.json`.
final class Quarantine: Sendable {
    enum State: Equatable, Sendable {
        case inflight
        case ok(build: String)
        case quarantined(build: String)

        init?(_ raw: String) {
            if raw == "inflight" { self = .inflight; return }
            if raw.hasPrefix("ok:") { self = .ok(build: String(raw.dropFirst(3))); return }
            if raw.hasPrefix("quarantined:") { self = .quarantined(build: String(raw.dropFirst(12))); return }
            return nil
        }

        var raw: String {
            switch self {
            case .inflight: "inflight"
            case .ok(let b): "ok:\(b)"
            case .quarantined(let b): "quarantined:\(b)"
            }
        }
    }

    let fileURL: URL
    let build: String
    private let entries: Mutex<[String: State]>
    /// Probes that were found `inflight` at launch and quarantined now (for the one notice).
    let newlyQuarantined: [String]

    static let fileName = "sensors-quarantine.json"

    init(directory: URL, build: String = Sysctl.osBuild) {
        fileURL = directory.appendingPathComponent(Self.fileName)
        self.build = build
        var loaded: [String: State] = [:]
        if let data = try? Data(contentsOf: fileURL),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (key, value) in raw { if let state = State(value) { loaded[key] = state } }
        }
        var fresh: [String] = []
        for (key, state) in loaded where state == .inflight {
            loaded[key] = .quarantined(build: build)
            fresh.append(key)
        }
        entries = Mutex(loaded)
        newlyQuarantined = fresh.sorted()
        if !fresh.isEmpty { save() }
    }

    func state(_ probeID: String) -> State? { entries.withLock { $0[probeID] } }

    /// True when the probe must not run this session.
    func isQuarantined(_ probeID: String) -> Bool {
        if case .quarantined(let b) = state(probeID) { return b == build }
        return false
    }

    /// True when the probe has not yet succeeded on this OS build, so its first call goes through
    /// the inflight check.
    func needsCheck(_ probeID: String) -> Bool {
        if case .ok(let b) = state(probeID) { return b != build }
        return true
    }

    /// Every probe currently switched off by the breaker.
    var quarantinedProbes: [String] {
        entries.withLock { all in
            all.compactMap { key, state in
                if case .quarantined(let b) = state, b == build { return key }
                return nil
            }.sorted()
        }
    }

    func markInflight(_ probeID: String) { set(probeID, .inflight) }
    func markOK(_ probeID: String) { set(probeID, .ok(build: build)) }

    /// A probe that failed its self-test on an unknown OS: off until the build changes.
    func markQuarantined(_ probeID: String) { set(probeID, .quarantined(build: build)) }

    /// "Try again" in Settings > Sensors.
    func reset(_ probeID: String) {
        entries.withLock { $0[probeID] = nil }
        save()
    }

    private func set(_ probeID: String, _ state: State) {
        let changed = entries.withLock { all -> Bool in
            guard all[probeID] != state else { return false }
            all[probeID] = state
            return true
        }
        if changed { save() }
    }

    /// Written atomically and flushed, so an `inflight` entry survives the crash it guards against.
    private func save() {
        let snapshot = entries.withLock { $0.mapValues(\.raw) }
        guard let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys, .prettyPrinted]) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            if let handle = try? FileHandle(forUpdating: fileURL) {
                try? handle.synchronize()
                try? handle.close()
            }
        } catch {
            // Without the file the breaker cannot protect the next launch; the probe still runs.
        }
    }
}

/// Hands out ONE `Quarantine` per hub, created on first use: a second instance would convert the
/// first one's `inflight` entries to `quarantined` and both would overwrite each other's file.
/// The engine (on the sensor queue) and the force stream (on the main actor) share it.
final class SharedQuarantine: Sendable {
    private let make: @Sendable () -> Quarantine?
    private let slot = Mutex<(made: Bool, value: Quarantine?)>((false, nil))

    init(_ make: @escaping @Sendable () -> Quarantine?) {
        self.make = make
    }

    func get() -> Quarantine? {
        slot.withLock { state in
            if !state.made {
                state = (true, make())
            }
            return state.value
        }
    }
}
