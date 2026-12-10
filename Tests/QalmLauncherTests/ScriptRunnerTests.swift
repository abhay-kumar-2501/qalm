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

    /// Where a test's scripts record every process they start (`echo $$ >> pids`), for `reap`.
    private func pidsFile(_ dir: URL) -> String { dir.appendingPathComponent("pids").path }

    /// Ends every process the test's scripts recorded, even when the test failed early (a failed
    /// `#require`, a hang): SIGTERM, then SIGKILL to whatever is still alive after a short bounded
    /// wait. A script that ignores SIGTERM once ran on for days after a failed run; now none can
    /// outlive its test. Only shells and `sleep` are signalled, so a reused pid is never hit.
    private func reap(_ dir: URL) {
        let text = (try? String(contentsOfFile: pidsFile(dir), encoding: .utf8)) ?? ""
        let pids = text.split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 1 && Self.isScriptProcess($0) }
        pids.forEach { kill($0, SIGTERM) }
        var alive = pids.filter { kill($0, 0) == 0 }
        for _ in 0..<20 where !alive.isEmpty {             // up to 0.5 s
            usleep(25_000)
            alive = alive.filter { kill($0, 0) == 0 }
        }
        alive.forEach { kill($0, SIGKILL) }
    }

    private static func isScriptProcess(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        let name = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash", "/bin/sleep"].contains(name)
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
        defer { reap(dir) }
        let script = try writeScript("#!/bin/sh\necho $$ >> '\(pidsFile(dir))'\nexec sleep 30\n", named: "slow.sh", in: dir)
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
        defer { reap(dir) }
        // The script ignores SIGTERM, then becomes `sleep 20` (the ignore survives exec): it holds
        // no CPU and, if everything else failed, still ends by itself. `reap` ends it with the
        // test either way. The ready file is written after the trap is set: SIGTERM is sent only
        // once the script ignores it (a fixed timeout raced the shell's start-up on a loaded
        // runner and killed it with 15).
        let ready = dir.appendingPathComponent("ready")
        let script = try writeScript("""
        #!/bin/sh
        echo $$ >> '\(pidsFile(dir))'
        trap '' TERM
        echo started
        : > '\(ready.path)'
        exec sleep 20
        """, named: "stubborn.sh", in: dir)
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
        defer { reap(dir) }
        let script = try writeScript("#!/bin/sh\necho $$ >> '\(pidsFile(dir))'\nexec sleep 30\n", named: "wait.sh", in: dir)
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
        defer { reap(dir) }
        let pids = pidsFile(dir)
        let script = try writeScript("""
        #!/bin/sh
        echo $$ >> '\(pids)'
        sleep 60 &
        echo $! >> '\(pids)'
        echo $! > '\(pidFile.path)'
        wait
        """, named: "kids.sh", in: dir)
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

    /// The script dies of SIGTERM, so the run ends at once; a child it started that ignores SIGTERM
    /// must still get SIGKILL after the grace. It used to survive: the job that owed the SIGKILL
    /// was released as soon as the run ended.
    @Test func aChildIgnoringSIGTERMIsKilledEvenAfterTheScriptIsGone() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { reap(dir) }
        let pids = pidsFile(dir)
        let childFile = dir.appendingPathComponent("child.pid")
        let ready = dir.appendingPathComponent("ready")
        // The child ignores SIGTERM, keeps no pipe open (so the run ends with the script) and
        // becomes `sleep 20`, which ends it by itself if everything else failed.
        let script = try writeScript("""
        #!/bin/sh
        echo $$ >> '\(pids)'
        (trap '' TERM; : > '\(ready.path)'; exec sleep 20) < /dev/null > /dev/null 2>&1 &
        echo $! >> '\(pids)'
        echo $! > '\(childFile.path)'
        wait
        """, named: "orphan.sh", in: dir)
        let runner = ProcessScriptRunner()
        let req = request(script, timeout: 60, killGrace: 0.5)
        let task = Task { await runner.run(req) }
        var childPID: pid_t = 0
        for _ in 0..<400 where childPID == 0 || !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(25))   // up to 10 s for the shells to start
            childPID = (try? String(contentsOf: childFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        try #require(childPID > 0 && FileManager.default.fileExists(atPath: ready.path))
        task.cancel()                                      // SIGTERM: the script dies, the child ignores it
        let result = await task.value
        #expect(result.stopped)
        #expect(result.signal == SIGTERM)
        var alive = true
        for _ in 0..<160 where alive {                     // up to 4 s: the 0.5 s grace, then SIGKILL
            try await Task.sleep(for: .milliseconds(25))
            alive = kill(childPID, 0) == 0
        }
        #expect(!alive)
    }

    @Test func aMissingExecutableReportsALaunchError() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = await ProcessScriptRunner().run(request(dir.appendingPathComponent("missing.sh")))
        #expect(result.launchError != nil)
        #expect(!result.succeeded)
    }
}
