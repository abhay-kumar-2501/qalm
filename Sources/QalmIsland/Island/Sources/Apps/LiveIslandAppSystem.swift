import AppKit
import CoreAudio
import Darwin
import Synchronization
import UniformTypeIdentifiers
import QalmCore

/// `IslandAppSystem` over public system calls: Core Audio process objects, NSRunningApplication, `proc_pidpath`, `sysctl`
/// (KERN_PROC_PID for the parent PID), LaunchServices via NSWorkspace, and Info.plist reads.
/// Called off the main thread by `IslandAppDirectory` (on its background queue), only when an
/// audio process is first seen or `audio.clients` changes (results are cached there).
final class LiveIslandAppSystem: IslandAppSystem {
    /// Apps that open http and https and view HTML (real browsers, not link pickers), refreshed
    /// at most hourly.
    private let browsers = Mutex<(paths: Set<String>, at: Date)?>(nil)
    /// How many live systems this process has made; the test harness asserts it never moves.
    @MainActor private(set) static var created = 0
    /// The bundle ID of each Core Audio process object, keyed by object and the PID it had when
    /// read (the PID is read every time: a recycled object ID with another PID is read afresh).
    /// Dropped with the object, on a failed list read, and when coreaudiod restarts.
    private let audioBundles = Mutex<[AudioObjectID: (pid: pid_t, bundleID: String?)]>([:])
    /// Hears of coreaudiod restarting; added and removed away from the main thread.
    nonisolated(unsafe) private var restartListener: IslandAudioRestartListener?   // set once in init

    /// `background`: where the listener is added and removed (a serial queue, away from main).
    /// `registrar`: the Core Audio calls (tests record them). Cheap and non-blocking: the
    /// registration is queued, not made here.
    @MainActor init(background: IslandBackground = .serial("qalm.island.apps.audio-listener"),
                    registrar: IslandAudioRestartRegistrar = .live()) {
        Self.created += 1
        let listener = IslandAudioRestartListener(registrar: registrar, background: background) { [weak self] in
            // coreaudiod restarted: every object ID may mean something else now.
            self?.audioBundles.withLock { $0.removeAll() }
        }
        restartListener = listener
        listener.start()
    }

    deinit { restartListener?.stop() }

    func process(pid: Int32) -> IslandRunningProcess? {
        if let app = NSRunningApplication(processIdentifier: pid) {
            return IslandRunningProcess(pid: pid, bundleID: app.bundleIdentifier, bundlePath: app.bundleURL?.path,
                                        executablePath: app.executableURL?.path ?? Self.executablePath(pid),
                                        localizedName: app.localizedName)
        }
        guard let path = Self.executablePath(pid) else { return nil }
        return IslandRunningProcess(pid: pid, bundleID: nil, bundlePath: nil, executablePath: path, localizedName: nil)
    }

    func parentPID(of pid: Int32) -> Int32? {
        guard let info = Self.kinfo(pid) else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }

    func startTime(pid: Int32) -> UInt64? {
        guard let info = Self.kinfo(pid) else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }

    private static func kinfo(_ pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        return info
    }

    func appPath(bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }

    func bundleInfo(atPath path: String) -> IslandBundleInfo? {
        guard let bundle = Bundle(path: path) else { return nil }
        let localized = bundle.localizedInfoDictionary ?? [:]
        let info = bundle.infoDictionary ?? [:]
        let name = (localized["CFBundleDisplayName"] ?? localized["CFBundleName"]
            ?? info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String
        return IslandBundleInfo(bundleID: bundle.bundleIdentifier,
                                name: name ?? FileManager.default.displayName(atPath: path),
                                category: info["LSApplicationCategoryType"] as? String)
    }

    func runningName(bundleID: String) -> String? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
    }

    func isBrowser(appPath: String) -> Bool {
        if let known = browsers.withLock({ $0 }), Date().timeIntervalSince(known.at) < 3600 {
            return known.paths.contains(appPath)
        }
        let workspace = NSWorkspace.shared
        func paths(_ urls: [URL]) -> Set<String> { Set(urls.map(\.path)) }
        var found = paths(workspace.urlsForApplications(toOpen: URL(string: "https://example.com")!))
        found.formIntersection(paths(workspace.urlsForApplications(toOpen: URL(string: "http://example.com")!)))
        found.formIntersection(paths(workspace.urlsForApplications(toOpen: UTType.html)))
        browsers.withLock { $0 = (found, Date()) }
        return found.contains(appPath)
    }

    func audioProcesses() -> [IslandAudioProcess]? {
        // A failed read is nil (not "nothing runs"), so the `audio.clients` fallback applies.
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = CoreAudioProperty.address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
            audioBundles.withLock { $0.removeAll() }
            return nil
        }
        let all = CoreAudioProperty.objects(system, kAudioHardwarePropertyProcessObjectList)
        if size > 0, all.isEmpty {
            audioBundles.withLock { $0.removeAll() }
            return nil
        }
        let listed = Set(all)
        audioBundles.withLock { cache in cache = cache.filter { listed.contains($0.key) } }
        return all.compactMap { process in
            let input = (CoreAudioProperty.value(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0) != 0
            let output = (CoreAudioProperty.value(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
            guard input || output else { return nil }
            let pid = CoreAudioProperty.value(process, kAudioProcessPropertyPID, pid_t(0)) ?? 0
            let bundleID: String?
            if let known = audioBundles.withLock({ $0[process] }), known.pid == pid {
                bundleID = known.bundleID
            } else {
                bundleID = CoreAudioProperty.string(process, kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
                audioBundles.withLock { $0[process] = (pid, bundleID) }
            }
            guard pid > 0 || bundleID != nil else { return nil }
            return IslandAudioProcess(pid: pid > 0 ? pid : nil, bundleID: bundleID, input: input, output: output)
        }
    }

    @MainActor func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? {
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil,
                                       queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { handler(pid) }
        }
        nonisolated(unsafe) let installed = token
        return ObservationToken { center.removeObserver(installed) }
    }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// The Core Audio calls behind the restart listener, so tests can see where they run.
struct IslandAudioRestartRegistrar: Sendable {
    /// Starts calling `handler` (on a background queue) whenever coreaudiod restarts.
    var add: @Sendable (_ handler: @escaping @Sendable () -> Void) -> Void
    /// Stops it (a no-op when nothing was added).
    var remove: @Sendable () -> Void

    /// `kAudioHardwarePropertyServiceRestarted` on the system object.
    static func live() -> IslandAudioRestartRegistrar {
        let registered = RegisteredBlock()
        return IslandAudioRestartRegistrar(
            add: { handler in
                var address = CoreAudioProperty.address(kAudioHardwarePropertyServiceRestarted)
                let queue = DispatchQueue.global(qos: .utility)
                let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
                registered.block = block
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
                registered.queue = queue
            },
            remove: {
                guard let block = registered.block, let queue = registered.queue else { return }
                var address = CoreAudioProperty.address(kAudioHardwarePropertyServiceRestarted)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
                registered.block = nil
                registered.queue = nil
            })
    }

    /// What was added, kept so the same block and queue can remove it. Only touched on the
    /// listener's serial background queue.
    private final class RegisteredBlock: @unchecked Sendable {
        var block: AudioObjectPropertyListenerBlock?
        var queue: DispatchQueue?
    }
}

/// Adds the coreaudiod-restart listener and removes it, both on one serial background queue, so
/// neither the Island's start (init) nor its stop (deinit) waits on Core Audio. Because the add
/// and the remove share the queue, a stop that arrives while the add is still queued runs after
/// it (and a stop before the add ever ran makes the add a no-op): the listener is never left behind.
final class IslandAudioRestartListener: Sendable {
    private let registrar: IslandAudioRestartRegistrar
    private let background: IslandBackground
    private let onRestart: @Sendable () -> Void
    /// Touched only on `background`; the lock covers a `background` that is not serial (inline in tests).
    private let state = Mutex<(stopped: Bool, added: Bool)>((false, false))

    init(registrar: IslandAudioRestartRegistrar, background: IslandBackground, onRestart: @escaping @Sendable () -> Void) {
        self.registrar = registrar
        self.background = background
        self.onRestart = onRestart
    }

    /// Queues the registration (returns at once).
    func start() {
        background.perform { [self] in
            let proceed = state.withLock { s in
                guard !s.stopped, !s.added else { return false }
                s.added = true
                return true
            }
            if proceed { registrar.add(onRestart) }
        }
    }

    /// Queues the removal (returns at once); safe to call from deinit and more than once.
    func stop() {
        background.perform { [self] in
            let remove = state.withLock { s in
                let wasAdded = s.added
                s.stopped = true
                s.added = false
                return wasAdded
            }
            if remove { registrar.remove() }
        }
    }
}
