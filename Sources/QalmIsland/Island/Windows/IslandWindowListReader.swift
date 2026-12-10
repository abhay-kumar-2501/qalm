import AppKit
import CoreGraphics
import QalmCore

/// Runs system reads off the main thread and hands each result back on main. `serial` is the
/// app's; `inline` runs the work in place (tests whose fakes answer at once).
struct IslandBackground: Sendable {
    let perform: @Sendable (@escaping @Sendable () -> Void) -> Void

    static func serial(_ label: String) -> IslandBackground {
        let queue = DispatchQueue(label: label, qos: .utility)
        return IslandBackground { queue.async(execute: $0) }
    }

    static let inline = IslandBackground { $0() }

    /// `work` on the background, then `deliver` on the main actor (in place when already on main).
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T, then deliver: @escaping @MainActor @Sendable (T) -> Void) {
        perform {
            let value = work()
            if Thread.isMainThread {
                MainActor.assumeIsolated { deliver(value) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { deliver(value) } }
            }
        }
    }
}

/// The one reader of the on-screen window list (`CGWindowListCopyWindowInfo`, a WindowServer
/// round trip) and the "automatically hide the menu bar" setting, shared by the Island and the
/// menu bar readout. Reads run off the main thread; the main thread only ever sees the last
/// result. Nothing polls here: a read happens when a caller asks (on its events), requests made
/// while a read runs are answered by one more read after it, and observers hear only of a list
/// or setting that changed.
@MainActor final class IslandWindowListReader {
    /// The system calls, all made on the background.
    struct Reads: Sendable {
        /// `CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)`.
        var windows: @Sendable () -> [[String: Any]]?
        /// A running app's bundle identifier (cached by PID, dropped when the app quits).
        var bundleID: @Sendable (Int32) -> String?
        /// The global `_HIHideMenuBar` value (read once, again only after it may have changed).
        var autoHidesMenuBar: @Sendable () -> Bool

        static let live = Reads(
            windows: { CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] },
            bundleID: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },   // thread safe
            autoHidesMenuBar: { MenuBarPresence.userAutoHidesMenuBar() })
    }

    /// The process's one live reader (never made in tests).
    static let shared = IslandWindowListReader(reads: .live, background: .serial("qalm.island.windows"))

    /// The last list read (empty before the first read).
    private(set) var windows: [IslandWindowInfo] = []
    /// The last `_HIHideMenuBar` read (false until read).
    private(set) var autoHidesMenuBar = false
    /// A read has landed (false until the first).
    private(set) var hasRead = false
    /// Reads started (Diagnostics and tests).
    private(set) var reads = 0

    private let background: IslandBackground
    private let worker: Worker
    private var running = false
    private var waiting: [@MainActor @Sendable ([IslandWindowInfo]) -> Void] = []
    private var again = false
    /// Bumped by every notification that the setting may have changed; a read that started
    /// before the bump does not count as current.
    private var preferenceGeneration = 0
    private var preferenceReadGeneration: Int?
    private var observers: [Int: @MainActor () -> Void] = [:]
    private var nextObserver = 0
    private var tokens: [(NotificationCenter, any NSObjectProtocol)] = []

    init(reads: Reads, background: IslandBackground, center: NotificationCenter = .default,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.background = background
        worker = Worker(reads: reads)
        // The setting changed (System Settings posts this), or the screens did (the visible frame
        // follows the setting): read it once more, with a fresh list.
        for (nc, name) in [(distributed, Notification.Name("AppleInterfaceMenuBarHidingChangedNotification")),
                           (center, NSApplication.didChangeScreenParametersNotification)] {
            tokens.append((nc, nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.preferencesMayHaveChanged() }
            }))
        }
        tokens.append((workspace, workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                        object: nil, queue: .main) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            else { return }
            MainActor.assumeIsolated { self?.forget(pid: pid) }
        }))
    }

    isolated deinit {
        for (nc, token) in tokens { nc.removeObserver(token) }
    }

    /// Reads the list (and the setting, when it may have changed) off the main thread; `done`
    /// gets the result on main. A request made while a read runs waits for the next read, so the
    /// answer is never older than the request.
    func refresh(_ done: (@MainActor @Sendable ([IslandWindowInfo]) -> Void)? = nil) {
        if let done { waiting.append(done) }
        guard !running else {
            again = true
            return
        }
        start()
    }

    /// Called on main after a list or the setting changed.
    func observe(_ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        nextObserver += 1
        let id = nextObserver
        observers[id] = handler
        return ObservationToken { [weak self] in
            performOnMain { self?.observers.removeValue(forKey: id) }
        }
    }

    private func start() {
        running = true
        again = false
        reads += 1
        let batch = waiting
        waiting.removeAll()
        let generation = preferenceGeneration
        let readPreference = preferenceReadGeneration != generation
        let worker = self.worker
        background.run({ worker.read(preference: readPreference) }) { [weak self] result in
            self?.finish(result, batch: batch, generation: readPreference ? generation : nil)
        }
    }

    private func finish(_ result: Worker.Result, batch: [@MainActor @Sendable ([IslandWindowInfo]) -> Void],
                        generation: Int?) {
        running = false
        hasRead = true
        var changed = result.windows != windows
        windows = result.windows
        if let generation, let value = result.autoHidesMenuBar {
            if generation == preferenceGeneration { preferenceReadGeneration = generation }
            changed = changed || value != autoHidesMenuBar
            autoHidesMenuBar = value
        }
        for done in batch { done(windows) }
        if changed { observers.values.forEach { $0() } }
        if again || !waiting.isEmpty { start() }
    }

    private func preferencesMayHaveChanged() {
        preferenceGeneration += 1
        refresh()
    }

    private func forget(pid: Int32) {
        let worker = self.worker
        background.perform { worker.forget(pid: pid) }
    }

    /// The background half: the reads and the bundle cache, touched only on the background.
    nonisolated private final class Worker: @unchecked Sendable {
        struct Result: Sendable {
            var windows: [IslandWindowInfo]
            var autoHidesMenuBar: Bool?
        }

        private let reads: Reads
        private var bundles: [Int32: String?] = [:]

        init(reads: Reads) { self.reads = reads }

        func read(preference: Bool) -> Result {
            let windows = IslandWindowListReader.parse(reads.windows() ?? []) { pid in
                if let hit = bundles[pid] { return hit }
                if bundles.count >= 256 { bundles.removeAll() }   // stay bounded
                let id = reads.bundleID(pid)
                bundles[pid] = .some(id)
                return id
            }
            return Result(windows: windows, autoHidesMenuBar: preference ? reads.autoHidesMenuBar() : nil)
        }

        func forget(pid: Int32) { bundles.removeValue(forKey: pid) }
    }

    /// The window list's entries as the Island reads them; status windows also get their name
    /// (when macOS gives it) and their owner's bundle (the never-cover rules).
    nonisolated static func parse(_ raw: [[String: Any]], bundleID: (Int32) -> String?) -> [IslandWindowInfo] {
        raw.compactMap { entry in
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            // Window numbers stay Int: some (our own status items) do not fit `CGWindowID`.
            let number = (entry[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            var info = IslandWindowInfo(number: number, layer: layer, bounds: bounds, ownerPID: pid,
                                        ownerName: entry[kCGWindowOwnerName as String] as? String)
            if layer == MenuBarOccupancy.statusItemLayer {
                info.name = entry[kCGWindowName as String] as? String
                info.ownerBundleID = bundleID(pid)
            }
            return info
        }
    }
}
