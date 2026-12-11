import Darwin
import Foundation
import Testing
@testable import QalmSensors

/// Finding 9: a command-line read always returns by its deadline and leaves no process behind.
/// The children are `/bin/sh` and `sleep`, killed again at the end of each test whatever happens.
/// Nothing here races a clock against process start-up: the timeout test starts its deadline only
/// once the child says it is ready, and the others use deadlines that are not what they test.
@Suite struct CommandRunnerTests {
    private func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The process IDs a script printed, one per line.
    private func pids(_ output: Data) -> [pid_t] {
        String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
    }

    /// True when `pid` no longer exists or is a zombie (dead, only waiting to be reaped). An orphan's
    /// zombie is reaped by launchd, which can be slow on a busy Mac; the process is dead either way.
    private func isGone(_ pid: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return true }
        return info.kp_proc.p_stat == SZOMB
    }

    /// True once the runner has reaped its direct child: the process table no longer lists it at all
    /// (a zombie is still listed). The runner reaps within `grace` after SIGKILL; if the child is
    /// slow to die on a busy Mac, a background thread reaps it the moment it does, so this waits for
    /// that to happen. Looked up with sysctl rather than waitpid, which would reap the zombie itself.
    private func reaped(_ pid: pid_t, within limit: TimeInterval = 10) -> Bool {
        func listed() -> Bool {
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            return sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 && size > 0
        }
        let end = uptime() + limit
        while uptime() < end {
            if !listed() { return true }
            usleep(10_000)
        }
        return !listed()
    }

    /// True once `pid` is gone.
    private func gone(_ pid: pid_t, within limit: TimeInterval = 3) -> Bool {
        let end = uptime() + limit
        while uptime() < end {
            if isGone(pid) { return true }
            usleep(10_000)
        }
        return isGone(pid)
    }

    @Test func aGrandchildHoldingThePipeCannotHoldTheRead() throws {
        let started = uptime()
        // A generous deadline: the point is that the 30 s sleep holding the pipe does not hold the read.
        let result = try #require(CommandRunner.execute("/bin/sh", ["-c", "sleep 30 & echo $!"], timeout: 20, grace: 0.3))
        let elapsed = uptime() - started
        let children = pids(result.output)
        defer { children.forEach { kill($0, SIGKILL) } }
        #expect(!result.timedOut)
        #expect(result.exitCode == 0)
        #expect(reaped(result.pid), "the shell was left as a zombie")
        #expect(children.count == 1)
        #expect(elapsed < 15)                  // well short of the 30 s sleep holding stdout
        for pid in children { #expect(gone(pid), "sleep \(pid) was left running") }
    }

    @Test func aChildIgnoringTerminateIsKilledByTheDeadline() throws {
        // The deadline starts when the shell prints "ready", after it has ignored TERM and started
        // its sleep, so a slow start-up on a busy Mac cannot make the test see a half-started child.
        let script = "trap '' TERM; echo $$; sleep 30 & echo $!; echo ready; wait"
        let result = try #require(CommandRunner.execute("/bin/sh", ["-c", script], timeout: 0.5, grace: 0.3,
                                                        readyMarker: Data("ready\n".utf8)))
        let children = pids(result.output)
        defer { children.forEach { kill($0, SIGKILL) } }
        #expect(result.timedOut)
        #expect(result.exitCode == nil)
        #expect(reaped(result.pid), "the killed shell was left as a zombie")
        #expect(children.count == 2)
        for pid in children { #expect(gone(pid), "\(pid) survived SIGTERM and SIGKILL") }
    }

    @Test func runReturnsTheOutputOnlyForASuccessfulExit() {
        #expect(CommandRunner.run("/bin/echo", ["hello"]) == "hello\n")
        #expect(CommandRunner.run("/usr/bin/false", []) == nil)
        #expect(CommandRunner.run("/nonexistent/tool", []) == nil)
    }

    /// More than a pipe buffer: the tool is never left blocked writing.
    @Test func longOutputIsReadWhole() {
        // A generous deadline: this checks that all the output is read, not how fast.
        let text = CommandRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"], timeout: 60)
        #expect(text?.count == 300_000)
    }
}
