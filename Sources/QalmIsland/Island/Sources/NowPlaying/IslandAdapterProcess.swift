import CryptoKit
import Foundation
import Security
import Synchronization

// The bundled mediaremote-adapter (vendor/mediaremote-adapter, built and signed by
// scripts/build-app.sh): `Contents/Resources/mediaremote-adapter.pl` and
// `Contents/Frameworks/MediaRemoteAdapter.framework`. Apple's own `/usr/bin/perl` loads the
// framework, so it may read the system's Now Playing; qalm never loads it itself.
//
// Hardening:
// - Only `/usr/bin/perl`, by absolute path, with a clean environment (no PERL5LIB, PERL5OPT,
//   VERSIONER_* or anything else of qalm's), `/` as the working directory, stdin and stderr
//   closed. Arguments are fixed; a command is an integer.
// - The script and framework only from inside qalm's own bundle, never a translocated copy.
// - Before every start the app bundle's signature is checked with its nested code (which seals
//   the script and the framework), and the framework must be signed by the app's own
//   certificate (any signature is enough only for an ad-hoc local build, whose seal covers it).

/// Where the adapter lives in the running app, once checked.
struct IslandAdapterPaths: Sendable, Equatable {
    let app: URL
    let script: URL
    let framework: URL

    static let perl = URL(fileURLWithPath: "/usr/bin/perl")
    /// The child's whole environment.
    static let environment = ["PATH": "/usr/bin:/bin"]
    static let scriptName = "mediaremote-adapter.pl"
    /// Blocking work (signature checks, waiting for a send) runs here: never on main or on Swift's
    /// cooperative threads.
    static let queue = DispatchQueue(label: "dev.qalm.island.nowplaying-adapter", qos: .utility)
    /// Sends wait here, apart from `queue`: a slow send never delays the stream's start, kill or restart.
    static let sendQueue = DispatchQueue(label: "dev.qalm.island.nowplaying-send", qos: .utility)
    static let frameworkName = "MediaRemoteAdapter.framework"

    /// The adapter inside `app` (a `.app` bundle, not translocated), if both pieces are there as
    /// plain files and folders. Pure but for file checks.
    static func locate(app: URL) -> IslandAdapterPaths? {
        let app = app.resolvingSymlinksInPath()
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/") else { return nil }
        let script = app.appendingPathComponent("Contents/Resources/\(scriptName)")
        let framework = app.appendingPathComponent("Contents/Frameworks/\(frameworkName)")
        let files = FileManager.default
        guard let scriptType = try? files.attributesOfItem(atPath: script.path)[.type] as? FileAttributeType,
              scriptType == .typeRegular,
              let frameworkType = try? files.attributesOfItem(atPath: framework.path)[.type] as? FileAttributeType,
              frameworkType == .typeDirectory,
              files.isExecutableFile(atPath: perl.path) else { return nil }
        return IslandAdapterPaths(app: app, script: script, framework: framework)
    }

    /// The check's outcome, kept for the session: the bundle is hashed once, not per press.
    private static let checked = Mutex<IslandAdapterPaths??>(nil)

    /// The running app's adapter, checked (signature included). Slow the first time (hashes the
    /// bundle), then remembered for the session: call off main.
    static func checkedForThisApp() -> IslandAdapterPaths? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if let known = checked.withLock({ $0 }) { return known }
        var result: IslandAdapterPaths?
        if let paths = locate(app: Bundle.main.bundleURL), verifySignatures(paths) { result = paths }
        checked.withLock { $0 = .some(result) }
        return result
    }

    /// The app's signature (nested code included: the framework, and the script in its sealed
    /// resources) is valid, and the framework is signed by the app's own leaf certificate.
    static func verifySignatures(_ paths: IslandAdapterPaths) -> Bool {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var appCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(paths.app as CFURL, [], &appCode) == errSecSuccess, let appCode,
              SecStaticCodeCheckValidity(appCode, flags, nil) == errSecSuccess else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(appCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return false }
        var requirement: SecRequirement?
        if let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            let digest = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
            guard SecRequirementCreateWithString("certificate leaf = H\"\(digest)\"" as CFString, [], &requirement)
                    == errSecSuccess else { return false }
        }
        var frameworkCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(paths.framework as CFURL, [], &frameworkCode) == errSecSuccess, let frameworkCode
        else { return false }
        return SecStaticCodeCheckValidity(frameworkCode, flags, requirement) == errSecSuccess
    }

    /// perl's arguments for one adapter function.
    func arguments(_ function: [String]) -> [String] { [script.path, framework.path] + function }

    /// After SIGTERM, a child still running this long gets SIGKILL.
    static let killSeconds: Double = 1

    /// `stream` with diffs, 100 ms debounce, times in microseconds.
    static let streamArguments = ["stream", "--debounce=100", "--micros"]
    static func sendArguments(_ command: IslandMediaCommand) -> [String] { IslandMediaRequest.command(command).arguments }

    /// A configured, not yet started perl process.
    func process(_ function: [String]) -> Process {
        let process = Process()
        process.executableURL = Self.perl
        process.arguments = arguments(function)
        process.environment = Self.environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}

/// The live `stream` process. Ends with this object at the latest.
final class IslandAdapterProcess: IslandNowPlayingStream, @unchecked Sendable {
    private let paths: IslandAdapterPaths
    private let lock = NSLock()
    private var process: Process?

    init(paths: IslandAdapterPaths) { self.paths = paths }

    func start(onData: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (IslandStreamExit) -> Void) -> Bool {
        let process = paths.process(IslandAdapterPaths.streamArguments)
        let output = Pipe()
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { onData(data) }
        }
        process.terminationHandler = { ended in
            onExit(IslandStreamExit(status: ended.terminationStatus))
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return false
        }
        lock.withLock { self.process = process }
        return true
    }

    /// SIGTERM, then SIGKILL after `killSeconds` if it is still running.
    func terminate() {
        let process = lock.withLock { () -> Process? in
            defer { self.process = nil }
            return self.process
        }
        guard let process, process.isRunning else { return }
        process.terminate()
        IslandAdapterPaths.queue.asyncAfter(deadline: .now() + IslandAdapterPaths.killSeconds) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    deinit { terminate() }
}

/// How a send ended.
enum IslandSendResult: Sendable, Equatable {
    /// The adapter exited 0.
    case success
    /// The player refused it, or it took too long: one miss, the helper itself is fine.
    case failed
    /// The helper cannot be used at all (missing, its signature did not check out, or it did not start).
    case unusable
}

/// Sends transport commands and seeks through the adapter's `send` and `seek`: one short perl
/// process per request, off the main thread, ended after `timeout` (SIGTERM, then SIGKILL) if it
/// has not finished.
protocol IslandMediaCommandSending: Sendable {
    func send(_ request: IslandMediaRequest) async -> IslandSendResult
}

struct IslandAdapterCommandSender: IslandMediaCommandSending {
    /// A send can take about 4 s (the adapter waits for the player); then it is ended.
    nonisolated static let timeout: Double = 5
    /// Sends this process started (tests assert it never moves).
    nonisolated static let sends = Mutex(0)

    func send(_ request: IslandMediaRequest) async -> IslandSendResult {
        await withCheckedContinuation { continuation in
            IslandAdapterPaths.sendQueue.async { continuation.resume(returning: Self.run(request)) }
        }
    }

    /// Blocking: runs on `IslandAdapterPaths.sendQueue`, never on main or the cooperative pool.
    private static func run(_ request: IslandMediaRequest) -> IslandSendResult {
        guard let paths = IslandAdapterPaths.checkedForThisApp() else { return .unusable }
        sends.withLock { $0 += 1 }
        let process = paths.process(request.arguments)
        process.standardOutput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return .unusable }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + IslandAdapterPaths.killSeconds) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                _ = done.wait(timeout: .now() + IslandAdapterPaths.killSeconds)
            }
            return .failed
        }
        return process.terminationReason == .exit && process.terminationStatus == 0 ? .success : .failed
    }
}

extension IslandAdapterPaths {
    /// The live stream for the running app, checked first (nil: missing, translocated or not
    /// signed as it should be, so the details fall back to the AppleScript adapters).
    static func makeLiveStream() async -> (any IslandNowPlayingStream)? {
        await withCheckedContinuation { continuation in
            queue.async {
                let paths = checkedForThisApp()
                if let paths { reapOrphansOnce(script: paths.script.path) }
                continuation.resume(returning: paths.map { IslandAdapterProcess(paths: $0) })
            }
        }
    }

    private static let reaped = Mutex(false)

    /// Once per launch: ends adapter children a previous qalm left behind (it crashed, so they
    /// were re-parented to launchd): this user's processes whose parent is 1 and whose arguments
    /// name this bundle's script exactly.
    static func reapOrphansOnce(script: String) {
        guard !reaped.withLock({ let done = $0; $0 = true; return done }) else { return }
        for pid in allPIDs() where isOrphanedAdapter(pid: pid, script: script) {
            kill(pid, SIGTERM)
        }
    }

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return found > 0 ? Array(pids.prefix(Int(found))).filter { $0 > 1 } : []
    }

    private static func isOrphanedAdapter(pid: pid_t, script: String) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_ppid == 1, info.pbi_uid == getuid() else { return false }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > 0, length < 1 << 20 else { return false }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return false }
        return isAdapterCommand(arguments(procArgs: Data(buffer.prefix(length))), script: script)
    }

    /// argv from a `KERN_PROCARGS2` buffer: argc, the executable path, padding, then argc
    /// NUL-terminated strings. Pure; [] for anything malformed.
    static func arguments(procArgs data: Data) -> [String] {
        let data = Data(data)
        guard data.count > 4 else { return [] }
        let argc = data.prefix(4).withUnsafeBytes { Int(Int32(littleEndian: $0.loadUnaligned(as: Int32.self))) }
        guard argc > 0, argc < 4096 else { return [] }
        var index = 4
        while index < data.count, data[index] != 0 { index += 1 }     // the executable path
        while index < data.count, data[index] == 0 { index += 1 }     // padding
        var out: [String] = []
        while out.count < argc, index < data.count {
            let end = data[index...].firstIndex(of: 0) ?? data.count
            out.append(String(decoding: data[index..<end], as: UTF8.self))
            index = end + 1
        }
        return out.count == argc ? out : []
    }

    /// argv is perl running exactly this script. Pure.
    static func isAdapterCommand(_ argv: [String], script: String) -> Bool {
        guard argv.count >= 2, (argv[0] as NSString).lastPathComponent.hasPrefix("perl") else { return false }
        return argv.dropFirst().first { !$0.hasPrefix("-") } == script
    }
}
