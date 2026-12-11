import Darwin
import Foundation
import IOKit

/// sysctl reads (public).
enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<end], as: UTF8.self)
    }

    static func int64(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        // 4-byte sysctls fill only the low half.
        if size == 4 { return Int64(Int32(truncatingIfNeeded: value)) }
        return value
    }

    static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    /// A `struct timeval` sysctl (`kern.boottime`, `kern.sleeptime`, `kern.waketime`); nil when unset.
    static func date(_ name: String) -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname(name, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    /// The OS build, "25F84".
    static var osBuild: String { string("kern.osversion") ?? "unknown" }
}

/// IORegistry reads. Read-only: there is no setter here or anywhere in this target (C11).
enum IORegistry {
    /// Every service matching `matching`, released after `body` runs for each.
    static func forEach(matching: CFDictionary?, _ body: (io_service_t) -> Void) {
        guard let matching else { return }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            body(service)
            IOObjectRelease(service)
        }
    }

    /// Services of class `name`.
    static func forEach(className name: String, _ body: (io_service_t) -> Void) {
        forEach(matching: IOServiceMatching(name), body)
    }

    /// The first service of class `name`; the caller releases it. 0 when absent.
    static func first(className name: String) -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    }

    /// One property, read key by key (SENSORS.md: never the whole dictionary of a large entry).
    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        guard entry != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func number(_ entry: io_registry_entry_t, _ key: String) -> Double? {
        (property(entry, key) as? NSNumber)?.doubleValue
    }

    /// All properties of a small entry. Do not use on `AppleSmartBattery`.
    static func properties(_ entry: io_registry_entry_t) -> [String: Any]? {
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return dict
    }
}

/// Runs a command-line tool shipped with macOS: absolute path, no shell, a time limit (CLI probes
/// have a 3 s budget, spec 4.1). Returns nil on launch failure, timeout or a non-zero exit.
///
/// It never waits longer than `timeout` plus `grace` (and a last short wait for the kill):
/// - The tool runs in its own process group and inherits no descriptor but its stdout pipe.
/// - The pipe and the tool's exit are watched together with one kqueue against a deadline, so a
///   descendant that keeps the pipe open (`helper &`) cannot block the read.
/// - On timeout the whole group gets SIGTERM, then SIGKILL after `grace`. A group left behind
///   by a tool that exited but whose descendants still hold the pipe gets the same.
enum CommandRunner {
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 3) -> String? {
        guard let result = execute(path, arguments, timeout: timeout), !result.timedOut, result.exitCode == 0
        else { return nil }
        return String(decoding: result.output, as: UTF8.self)
    }

    struct Result: Sendable {
        var pid: pid_t
        var output: Data
        /// The tool did not exit within the timeout and was killed.
        var timedOut: Bool
        /// The exit status, nil when the tool was killed by a signal (or not reaped in time).
        var exitCode: Int32?
    }

    /// Seconds between SIGTERM and SIGKILL.
    static let defaultGrace: TimeInterval = 0.5

    /// How long a tool may take to print `readyMarker` before the real deadline starts (test seam only).
    static let readyCap: TimeInterval = 30

    /// Launches `path` and collects its stdout. nil when it cannot be launched.
    /// `readyMarker` is for tests: when set, the `timeout` starts counting once the tool has printed
    /// that text (capped at `readyCap`), so a slow start on a busy Mac cannot eat the deadline.
    /// Production callers leave it nil and the deadline starts at launch.
    static func execute(_ path: String, _ arguments: [String], timeout: TimeInterval,
                        grace: TimeInterval = defaultGrace, readyMarker: Data? = nil) -> Result? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let readEnd = fds[0], writeEnd = fds[1]
        // Close-on-exec on both ends, so a tool another thread launches meanwhile never inherits
        // them; the child's stdout is a dup, which clears the flag.
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        guard let pid = spawn(path, arguments, stdout: writeEnd) else {
            close(readEnd)
            close(writeEnd)
            return nil
        }
        close(writeEnd)   // only the tool (and what it starts) holds the write end now
        defer { close(readEnd) }
        _ = fcntl(readEnd, F_SETFL, fcntl(readEnd, F_GETFL) | O_NONBLOCK)

        let watch = Watch(pid: pid, pipe: readEnd)
        defer { watch.close() }
        var output = Data()
        var eof = false
        var exited = false
        var deadline = Watch.now + (readyMarker == nil ? timeout : readyCap)
        var waitingForReady = readyMarker != nil
        func handle(_ event: Watch.Event) {
            switch event {
            case .readable:
                let ended = drain(readEnd, into: &output)
                if waitingForReady, let readyMarker, output.range(of: readyMarker) != nil {
                    waitingForReady = false
                    deadline = Watch.now + timeout
                }
                if ended {
                    eof = true
                    watch.stopReading()   // the pipe stays readable at end of file
                }
            case .exited: exited = true
            }
        }
        while !exited {
            guard let event = watch.wait(until: deadline) else { break }   // timed out
            handle(event)
        }
        if !eof { handle(.readable) }   // what the tool wrote before it exited
        let timedOut = !exited
        if timedOut || !eof {
            // Still running, or gone but something it started holds the pipe: end the group.
            kill(-pid, SIGTERM)
            let graceEnd = Watch.now + grace
            while !(exited && (eof || timedOut)) {
                guard let event = watch.wait(until: graceEnd) else { break }
                handle(event)
            }
            kill(-pid, SIGKILL)
        }
        return Result(pid: pid, output: output, timedOut: timedOut, exitCode: reap(pid, within: grace))
    }

    /// posix_spawn with its own process group, default signal handling, stdin and stderr on
    /// /dev/null, stdout on `stdout`, and every other descriptor closed.
    private static func spawn(_ path: String, _ arguments: [String], stdout: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var noSignals: sigset_t = 0
        var allSignals: sigset_t = ~0
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setpgroup(&attributes, 0)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attributes, Int16(flags))
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attributes, argv, envp) == 0 else { return nil }
        return pid
    }

    /// Reads everything available now. True at end of file (every writer closed the pipe).
    private static func drain(_ fd: Int32, into output: inout Data) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                output.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return true
            } else if errno == EINTR {
                continue
            } else {
                return false   // EAGAIN: nothing more right now
            }
        }
    }

    /// Collects the tool's exit status. After SIGKILL it is normally immediate; if the process
    /// cannot even die (stuck in the kernel), it is reaped in the background and the call returns.
    private static func reap(_ pid: pid_t, within limit: TimeInterval) -> Int32? {
        let watch = Watch(pid: pid, pipe: nil)
        defer { watch.close() }
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid { return exitCode(status) }
        _ = watch.wait(until: Watch.now + limit)
        if waitpid(pid, &status, WNOHANG) == pid { return exitCode(status) }
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
        return nil
    }

    /// The exit code of a normal exit, nil for a signal.
    private static func exitCode(_ status: Int32) -> Int32? {
        status & 0x7f == 0 ? (status >> 8) & 0xff : nil
    }

    /// One kqueue on the tool's exit and, optionally, its pipe.
    private final class Watch {
        enum Event { case readable, exited }
        private let queue: Int32
        private let pipe: Int32?
        private var exitSeen = false

        init(pid: pid_t, pipe: Int32?) {
            queue = kqueue()
            self.pipe = pipe
            var changes = [kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                                  fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)]
            if let pipe {
                changes.append(kevent(ident: UInt(pipe), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD),
                                      fflags: 0, data: 0, udata: nil))
            }
            // A tool that already exited cannot be watched (ESRCH): it reads as exited at once.
            for var change in changes {
                if kevent(queue, &change, 1, nil, 0, nil) != 0, change.filter == Int16(EVFILT_PROC) {
                    exitSeen = true
                }
            }
            // Exited before the watch was set up: a zombie may never fire it. Checked without reaping.
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid {
                exitSeen = true
            }
        }

        func stopReading() {
            guard let pipe else { return }
            var change = kevent(ident: UInt(pipe), filter: Int16(EVFILT_READ), flags: UInt16(EV_DELETE),
                                fflags: 0, data: 0, udata: nil)
            _ = kevent(queue, &change, 1, nil, 0, nil)
        }

        /// One kevent wait is at most a day; a longer deadline just loops.
        static let longestWait: TimeInterval = 86_400

        /// Seconds of uptime: a clock change never stretches a deadline.
        static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

        /// The next event, or nil at `deadline` (`now` based). An exit seen while setting up is
        /// reported first.
        func wait(until deadline: TimeInterval) -> Event? {
            if exitSeen {
                exitSeen = false
                return .exited
            }
            while true {
                // Clamped: an infinite or huge timeout must not trap in `Int(_:)`; NaN waits not at all.
                let left = deadline - Self.now
                let remaining = left.isNaN ? 0 : min(max(0, left), Self.longestWait)
                var timeout = timespec(tv_sec: Int(remaining), tv_nsec: Int((remaining - remaining.rounded(.down)) * 1e9))
                var event = kevent()
                let count = kevent(queue, nil, 0, &event, 1, &timeout)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    if Self.now < deadline { continue }   // a clamped wait ran out early
                    return nil
                }
                if event.filter == Int16(EVFILT_PROC) {
                    exitSeen = false   // reported now
                    return .exited
                }
                return .readable
            }
        }

        func close() { Darwin.close(queue) }
    }
}

/// Four-character codes (CoreAudio transports, SMC keys).
enum FourCC {
    static func string(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? String(value)
    }

    static func value(_ string: String) -> UInt32 {
        string.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Dates as text leaves: ISO 8601 with the local offset, so exports are unambiguous.
enum SensorDate {
    static func text(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
