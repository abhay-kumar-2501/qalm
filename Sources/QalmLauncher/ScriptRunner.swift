import Darwin
import Foundation

/// One run of a script command.
struct ScriptRunRequest: Sendable, Equatable {
    static let defaultOutputLimit = 1_048_576   // 1 MB of stdout and stderr together
    static let defaultKillGrace: Double = 2

    var executable: URL
    var arguments: [String]
    var workingDirectory: URL
    var environment: [String: String]
    /// Seconds until SIGTERM.
    var timeout: Double
    /// Seconds from SIGTERM to SIGKILL.
    var killGrace: Double = defaultKillGrace
    var outputLimit: Int = defaultOutputLimit
}

struct ScriptRunResult: Sendable, Equatable {
    var output: String
    /// True when output beyond `outputLimit` was dropped.
    var truncated: Bool
    /// The exit status, or the signal number when `signal` is set.
    var exitCode: Int32
    /// Set when the process died of a signal.
    var signal: Int32?
    var duration: Double
    var timedOut: Bool
    var stopped: Bool
    var launchError: String?

    var succeeded: Bool { launchError == nil && signal == nil && exitCode == 0 && !timedOut && !stopped }

    /// "exit 0", "timed out", "stopped", "signal 9", "could not start: …".
    var statusText: String {
        if let launchError { return "could not start: \(launchError)" }
        if timedOut { return "timed out" }
        if stopped { return "stopped" }
        if let signal { return "signal \(signal)" }
        return "exit \(exitCode)"
    }

    var firstLine: String {
        output.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// Runs a script process. Cancelling the calling task stops it: SIGTERM, then SIGKILL after
/// `killGrace`. Tests inject a fake.
protocol ScriptProcessRunning: Sendable {
    func run(_ request: ScriptRunRequest) async -> ScriptRunResult
}

/// `Process`-backed runner.
final class ProcessScriptRunner: ScriptProcessRunning {
    init() {}

    func run(_ request: ScriptRunRequest) async -> ScriptRunResult {
        let job = ScriptJob(request: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in job.start(continuation) }
        } onCancel: {
            job.stop()
        }
    }
}

/// A process pid together with when it started. A pid alone can be reused by an unrelated
/// process; the pair cannot.
struct ProcessIdentity: Hashable, Sendable {
    var pid: pid_t
    var startSeconds: UInt64
    var startMicroseconds: UInt64

    /// The running process with this pid, or nil when there is none.
    static func current(_ pid: pid_t) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessIdentity(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }

    /// The identities that are still the same process: a pid that is gone, or that now belongs to
    /// a process that started later, is dropped.
    static func stillRunning(_ identities: [ProcessIdentity], lookup: (pid_t) -> ProcessIdentity?) -> [ProcessIdentity] {
        identities.filter { lookup($0.pid) == $0 }
    }
}

/// One process with its output pipe. All mutable state is behind `lock`.
private final class ScriptJob: @unchecked Sendable {
    private let request: ScriptRunRequest
    private let lock = NSLock()
    private let process = Process()
    private let pipe = Pipe()
    private var buffer = Data()
    private var truncated = false
    private var reachedEOF = false
    private var exited = false
    private var finished = false
    private var timedOut = false
    private var stopRequested = false
    private var launched = false
    private var continuation: CheckedContinuation<ScriptRunResult, Never>?
    private var start = Date()
    /// After the process exits, a child it left behind may keep the pipe open; stop waiting then.
    private static let drainGrace: Double = 0.5

    init(request: ScriptRunRequest) { self.request = request }

    func start(_ continuation: CheckedContinuation<ScriptRunResult, Never>) {
        lock.lock()
        self.continuation = continuation
        let alreadyStopped = stopRequested
        lock.unlock()
        if alreadyStopped {
            finish(launchError: nil)
            return
        }

        process.executableURL = request.executable
        process.arguments = request.arguments
        process.currentDirectoryURL = request.workingDirectory
        process.environment = request.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.read(handle.availableData)
        }
        process.terminationHandler = { [weak self] _ in self?.processExited() }

        start = Date()
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            finish(launchError: error.localizedDescription)
            return
        }
        lock.lock()
        launched = true
        let stopNow = stopRequested
        lock.unlock()
        if stopNow { terminate() }

        let timeout = request.timeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let running = !self.exited
            if running { self.timedOut = true }
            self.lock.unlock()
            if running { self.terminate() }
        }
    }

    func stop() {
        lock.lock()
        stopRequested = true
        let running = launched && !exited
        lock.unlock()
        if running { terminate() }
    }

    /// SIGTERM now to the script and everything it started, SIGKILL after the grace period to
    /// whatever is still alive. The script is not a process-group leader (Foundation's `Process`
    /// cannot make it one), so its descendants are found through the process table; they are
    /// listed now because they are re-parented to launchd once the script itself is gone.
    /// Each one is remembered with its start time, so that a pid the system hands to an
    /// unrelated process during the grace period is never killed.
    private func terminate() {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        let family = ([pid] + Self.descendants(of: pid)).compactMap(ProcessIdentity.current)
        family.forEach { kill($0.pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + request.killGrace) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let scriptRunning = !self.exited
            self.lock.unlock()
            // Anything started after the first signal (by a script that ignored SIGTERM) too: below
            // the script while it runs, below whichever of the first family is still alive after.
            let alive = ProcessIdentity.stillRunning(family, lookup: ProcessIdentity.current)
            let roots = scriptRunning ? [pid] : alive.map(\.pid)
            let late = roots.flatMap(Self.descendants(of:)).compactMap(ProcessIdentity.current)
            let targets = ProcessIdentity.stillRunning(Array(Set(family + late)), lookup: ProcessIdentity.current)
            for target in targets where target.pid != pid || scriptRunning {
                kill(target.pid, SIGKILL)
            }
        }
    }

    /// Every process below `pid`.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var queue = [pid]
        while let next = queue.popLast() {
            var children = [pid_t](repeating: 0, count: 256)
            // `proc_listchildpids` returns the number of pids (libproc divides the byte count).
            let count = proc_listchildpids(next, &children, Int32(children.count * MemoryLayout<pid_t>.size))
            guard count > 0 else { continue }
            for child in children.prefix(min(Int(count), children.count)) where child > 0 && !result.contains(child) {
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    private func read(_ data: Data) {
        lock.lock()
        if data.isEmpty {
            reachedEOF = true
            lock.unlock()
            pipe.fileHandleForReading.readabilityHandler = nil
            finishIfDone()
            return
        }
        let room = request.outputLimit - buffer.count
        if room > 0 { buffer.append(data.prefix(room)) }
        if data.count > room { truncated = true }
        lock.unlock()
    }

    private func processExited() {
        lock.lock()
        exited = true
        lock.unlock()
        finishIfDone()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.drainGrace) { [weak self] in
            self?.pipe.fileHandleForReading.readabilityHandler = nil
            self?.finish(launchError: nil)
        }
    }

    private func finishIfDone() {
        lock.lock()
        let done = exited && reachedEOF
        lock.unlock()
        if done { finish(launchError: nil) }
    }

    private func finish(launchError: String?) {
        lock.lock()
        guard !finished, let continuation else { lock.unlock(); return }
        finished = true
        self.continuation = nil
        let didLaunch = launched
        var result = ScriptRunResult(output: String(decoding: buffer, as: UTF8.self), truncated: truncated,
                                     exitCode: 0, signal: nil, duration: Date().timeIntervalSince(start),
                                     timedOut: timedOut, stopped: stopRequested && !timedOut, launchError: launchError)
        lock.unlock()
        if didLaunch {
            result.exitCode = process.terminationStatus
            if process.terminationReason == .uncaughtSignal { result.signal = process.terminationStatus }
        } else if launchError == nil {
            result.duration = 0
        }
        continuation.resume(returning: result)
    }
}
