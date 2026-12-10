import Darwin
import Foundation
import Testing
@testable import QalmSensors

/// Finding 9: a command-line read always returns by its deadline and leaves no process behind.
/// The children are `/bin/sh` and `sleep`, killed again at the end of each test whatever happens.
@Suite struct CommandRunnerTests {
    private func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The process IDs a script printed, one per line.
    private func pids(_ output: Data) -> [pid_t] {
        String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
    }

    /// True once `pid` is gone (reaped by us or, for an orphan, by launchd).
    private func gone(_ pid: pid_t, within limit: TimeInterval = 3) -> Bool {
        let end = uptime() + limit
        while uptime() < end {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            usleep(10_000)
        }
        return false
    }

    @Test func aGrandchildHoldingThePipeCannotHoldTheRead() throws {
        let started = uptime()
        let result = try #require(CommandRunner.execute("/bin/sh", ["-c", "sleep 30 & echo $!"], timeout: 3, grace: 0.3))
        let elapsed = uptime() - started
        let children = pids(result.output)
        defer { children.forEach { kill($0, SIGKILL) } }
        #expect(!result.timedOut)
        #expect(result.exitCode == 0)
        #expect(children.count == 1)
        #expect(elapsed < 1.5)                 // the 30 s sleep holding stdout did not hold the read
        for pid in children { #expect(gone(pid), "sleep \(pid) was left running") }
    }

    @Test func aChildIgnoringTerminateIsKilledByTheDeadline() throws {
        let started = uptime()
        let script = "trap '' TERM; echo $$; sleep 30 & echo $!; wait"
        let result = try #require(CommandRunner.execute("/bin/sh", ["-c", script], timeout: 0.5, grace: 0.3))
        let elapsed = uptime() - started
        let children = pids(result.output)
        defer { children.forEach { kill($0, SIGKILL) } }
        #expect(result.timedOut)
        #expect(result.exitCode == nil)
        #expect(children.count == 2)
        #expect(elapsed < 0.5 + 0.3 + 0.5)     // timeout, grace, and a moment for the kill
        for pid in children { #expect(gone(pid), "\(pid) survived SIGTERM and SIGKILL") }
    }

    @Test func runReturnsTheOutputOnlyForASuccessfulExit() {
        #expect(CommandRunner.run("/bin/echo", ["hello"]) == "hello\n")
        #expect(CommandRunner.run("/usr/bin/false", []) == nil)
        #expect(CommandRunner.run("/nonexistent/tool", []) == nil)
    }

    /// More than a pipe buffer: the tool is never left blocked writing.
    @Test func longOutputIsReadWhole() {
        let text = CommandRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"])
        #expect(text?.count == 300_000)
    }
}
