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
    nonisolated(unsafe) private var restartListener: AudioObjectPropertyListenerBlock?   // set once in init

    @MainActor init() {
        Self.created += 1
        // coreaudiod restarted: every object ID may mean something else now.
        var address = CoreAudioProperty.address(kAudioHardwarePropertyServiceRestarted)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.audioBundles.withLock { $0.removeAll() }
        }
        restartListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.global(qos: .utility), listener)
    }

    deinit {
        guard let restartListener else { return }
        var address = CoreAudioProperty.address(kAudioHardwarePropertyServiceRestarted)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                               DispatchQueue.global(qos: .utility), restartListener)
    }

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
