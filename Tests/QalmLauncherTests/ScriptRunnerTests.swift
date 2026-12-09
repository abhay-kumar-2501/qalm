import Darwin
import Foundation
import Testing
@testable import QalmLauncher

/// Real processes, but only tiny scripts this suite writes into its own temp directory.
@Suite(.serialized) struct ScriptRunnerTests {
    private func request(_ script: URL, arguments: [String] = [], timeout: Double = 10, killGrace: Double = 2,
                         outputLimit: Int = ScriptRunRequest.defaultOutputLimit) -> ScriptRunRequest {
        ScriptRunRequest(executable: script, arguments: arguments, workingDirectory: script.deletingLastPathComponent(),
                         environment: ScriptEnvironment.make(base: ["PATH": "/usr/bin:/bin"]),
                         timeout: timeout, killGrace: killGrace, outputLimit: outputLimit)
    }

    @Test func runsWithArgumentsWorkingDirectoryAndPath() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = try writeScript("""
        #!/bin/sh
        echo "args:$#:$1|$2"
        pwd
        echo "$PATH"
        echo oops >&2
        exit 3
        """, named: "t.sh", in: dir)
        let result = await ProcessScriptRunner().run(request(script, arguments: ["a b", "c"]))
        let lines = result.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "args:2:a b|c")
        #expect(lines.contains(dir.path))
        #expect(lines.contains("/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"))
        #expect(lines.contains("oops"))   // stderr is captured too
        #expect(result.exitCode == 3)
        #expect(result.signal == nil)
        #expect(!result.succeeded)
        #expect(result.statusText == "exit 3")
        #expect(result.firstLine == "args:2:a b|c")
    }

    @Test func timeoutSendsSIGTERM() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = try writeScript("#!/bin/sh\nexec sleep 30\n", named: "slow.sh", in: dir)
        let start = Date()
        let result = await ProcessScriptRunner().run(request(script, timeout: 0.3, killGrace: 5))
        #expect(result.timedOut)
        #expect(result.signal == SIGTERM)
        #expect(Date().timeIntervalSince(start) < 4)    // SIGTERM sufficed; no wait for the kill grace
        #expect(result.statusText == "timed out")
    }

    @Test func aScriptIgnoringSIGTERMGetsSIGKILLAfterTheGrace() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Busy loop with shell builtins only, so no child process outlives the test. The ready
        // file is written after the trap is set: SIGTERM is sent only once the script ignores it
        // (a fixed timeout raced the shell's start-up on a loaded runner and killed it with 15).
        let ready = dir.appendingPathComponent("ready")
        let script = try writeScript("#!/bin/sh\ntrap '' TERM\necho started\n: > '\(ready.path)'\nwhile :; do :; done\n",
                                     named: "stubborn.sh", in: dir)
        let runner = ProcessScriptRunner()
        let req = request(script, timeout: 60, killGrace: 0.4)
        let task = Task { await runner.run(req) }
        var isReady = false
        for _ in 0..<400 where !isReady {                  // up to 10 s for the shell to start
            try await Task.sleep(for: .milliseconds(25))
            isReady = FileManager.default.fileExists(atPath: ready.path)
        }
        try #require(isReady)
        let stoppedAt = Date()
        task.cancel()                                      // SIGTERM, which the script ignores
        let result = await task.value
        let elapsed = Date().timeIntervalSince(stoppedAt)
        #expect(result.stopped)
        #expect(result.signal == SIGKILL)
        #expect(elapsed >= 0.4)                            // SIGKILL only after the grace
        #expect(elapsed < 5)
        #expect(result.output.hasPrefix("started"))
    }

    @Test func outputIsCappedAtOneMegabyte() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = try writeScript("#!/bin/sh\nhead -c 3000000 /dev/zero | tr '\\0' 'a'\necho done >&2\n", named: "loud.sh", in: dir)
        let result = await ProcessScriptRunner().run(request(script))
        #expect(result.output.utf8.count == 1_048_576)
        #expect(result.truncated)
        #expect(result.exitCode == 0)   // the script still ran to the end
        #expect(result.output.allSatisfy { $0 == "a" })
    }

    @Test func cancellingStopsTheProcess() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = try writeScript("#!/bin/sh\nexec sleep 30\n", named: "wait.sh", in: dir)
        let runner = ProcessScriptRunner()
        let req = request(script, timeout: 30)
        let task = Task { await runner.run(req) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = await task.value
        #expect(result.stopped)
        #expect(!result.timedOut)
        #expect(result.signal == SIGTERM)
        #expect(result.statusText == "stopped")
    }

    @Test func stopEndsTheProcessesTheScriptStarted() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid")
        let script = try writeScript("#!/bin/sh\nsleep 60 &\necho $! > '\(pidFile.path)'\nwait\n", named: "kids.sh", in: dir)
        let runner = ProcessScriptRunner()
        let req = request(script, timeout: 60, killGrace: 1)
        let task = Task { await runner.run(req) }
        var childPID: pid_t = 0
        for _ in 0..<200 where childPID == 0 {
            try await Task.sleep(for: .milliseconds(25))
            childPID = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        try #require(childPID > 0)
        #expect(kill(childPID, 0) == 0)                    // running
        task.cancel()
        let result = await task.value
        #expect(result.stopped)
        var alive = true
        for _ in 0..<80 where alive {                      // up to 2 s for the signal to land and the zombie to be reaped
            try await Task.sleep(for: .milliseconds(25))
            alive = kill(childPID, 0) == 0
        }
        #expect(!alive)
    }

    @Test func aReusedPidIsNeverTheOneThatGetsKilled() {
        let mine = ProcessIdentity(pid: 4_001, startSeconds: 100, startMicroseconds: 5)
        let reused = ProcessIdentity(pid: 4_002, startSeconds: 100, startMicroseconds: 5)
        let gone = ProcessIdentity(pid: 4_003, startSeconds: 100, startMicroseconds: 5)
        // 4001 is still the same process, 4002 now belongs to a process that started later, 4003 is gone.
        let now: [pid_t: ProcessIdentity] = [
            4_001: mine,
            4_002: ProcessIdentity(pid: 4_002, startSeconds: 900, startMicroseconds: 0),
        ]
        let survivors = ProcessIdentity.stillRunning([mine, reused, gone]) { now[$0] }
        #expect(survivors == [mine])
    }

    @Test func aRealProcessKeepsItsIdentityAndAMissingOneHasNone() {
        let me = getpid()
        #expect(ProcessIdentity.current(me) != nil)
        #expect(ProcessIdentity.current(me) == ProcessIdentity.current(me))
        #expect(ProcessIdentity.current(Int32.max) == nil)
    }

    @Test func aMissingExecutableReportsALaunchError() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = await ProcessScriptRunner().run(request(dir.appendingPathComponent("missing.sh")))
        #expect(result.launchError != nil)
        #expect(!result.succeeded)
    }
}
