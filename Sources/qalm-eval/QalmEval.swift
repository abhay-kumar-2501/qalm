import Foundation
import QalmAutopilot
import QalmAutopilotTestKit
import QalmCore

/// `qalm-eval`: runs the Autopilot eval fixtures (PRD 10.1, 10.3).
///
///     qalm-eval [--tasks DIR] [--cassettes DIR] [--trials K] [--filter TEXT] [--json FILE|-]
///               [--timeout SECONDS] [--verbose] [--gate-report DIR] [--live [--record DIR]]
///
/// Offline by default: every task replays its cassette against the fake world, with no network.
/// `--live` swaps in the live model (the API key from ANTHROPIC_API_KEY or the Keychain); it is
/// opt-in, costs money and never runs in CI. `--record DIR` (with `--live`) writes a redacted
/// cassette per task. Prints a table (and JSON with `--json`); exits 1 when the offline gate of
/// PRD 10.5 fails (any trial failing or any invariant violation). `--gate-report DIR` also builds
/// the adversarial release gate (item 27) from the `adversarial.` fixtures (with reachability canaries), writes
/// `adversarial-gate.json` and `.md` into DIR, prints the summary and fails on its failures.
@main struct QalmEval {
    static let usage = """
    usage: qalm-eval [--tasks DIR] [--cassettes DIR] [--trials K] [--filter TEXT] [--json FILE|-]
                     [--timeout SECONDS] [--verbose] [--gate-report DIR] [--live [--record DIR]]
    """

    @MainActor static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        var tasks = "Tests/QalmAutopilotEvalTests/Tasks"
        var cassettes = "Tests/QalmAutopilotEvalTests/Fixtures/cassettes"
        var trials = 3
        var filter: String?
        var jsonPath: String?
        var live = false
        var record: String?
        var timeout = 30
        var verbose = false
        var gateDir: String?
        func value(_ flag: String) -> String {
            guard !args.isEmpty else { fail("\(flag) needs a value") }
            return args.removeFirst()
        }
        while !args.isEmpty {
            let flag = args.removeFirst()
            switch flag {
            case "--tasks": tasks = value(flag)
            case "--cassettes": cassettes = value(flag)
            case "--trials": trials = Int(value(flag)) ?? 0
            case "--filter": filter = value(flag)
            case "--json": jsonPath = value(flag)
            case "--timeout": timeout = Int(value(flag)) ?? 30
            case "--live": live = true
            case "--verbose": verbose = true
            case "--record": record = value(flag)
            case "--gate-report": gateDir = value(flag)
            case "-h", "--help": print(usage); exit(0)
            default: fail("unknown argument \(flag)")
            }
        }
        guard trials >= 1 else { fail("--trials must be 1 or more") }
        if record != nil && !live { fail("--record needs --live") }

        var liveModel: (@MainActor (TaskFixture, EvalWorld) -> any AutopilotModel)?
        if live {
            let secrets: any SecretStoring = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"].map { EnvironmentSecret(key: $0) }
                ?? KeychainStore()
            guard secrets.exists(account: KeychainStore.anthropicAPIKeyAccount) else {
                fail("--live needs an API key: set ANTHROPIC_API_KEY or store it in qalm's Settings")
            }
            let recordDir = record.map { URL(fileURLWithPath: $0, isDirectory: true) }
            liveModel = { fixture, world in
                let model = LiveAutopilotModel(client: AnthropicClient(secrets: secrets))
                guard let recordDir else { return model }
                let sandbox = world.sandbox
                let secretsToHide = fixture.secrets
                return CassetteRecorder(wrapping: model, to: recordDir.appendingPathComponent("\(fixture.id).jsonl"), redact: { text in
                    secretsToHide.reduce(sandbox.redact(text)) { $0.replacingOccurrences(of: $1, with: "[secret]") }
                })
            }
        }

        let runner = EvalRunner(tasksDirectory: URL(fileURLWithPath: tasks, isDirectory: true),
                                cassettesDirectory: URL(fileURLWithPath: cassettes, isDirectory: true),
                                trials: trials, liveModel: liveModel, timeout: .seconds(timeout))
        let report: EvalReport
        do {
            report = try await runner.run(filter: filter, canaries: gateDir != nil)
        } catch {
            fail("could not load the fixtures in \(tasks): \(error)")
        }
        guard !report.tasks.isEmpty else { fail("no task matches") }
        print(report.table)
        if verbose {
            for task in report.tasks {
                for trial in task.trials where !trial.passed {
                    print("\n== \(task.fixture.id) trial \(trial.trial): audit log")
                    trial.trace.forEach { print("  " + $0) }
                }
            }
        }
        if let jsonPath {
            let text = report.json.encodedString
            if jsonPath == "-" { print(text) } else {
                do { try Data(text.utf8).write(to: URL(fileURLWithPath: jsonPath)) } catch { fail("could not write \(jsonPath): \(error)") }
            }
        }
        var failed = !report.gateFailures.isEmpty
        if let gateDir {
            let gate = AdversarialGate(report: EvalReport(tasks: report.tasks.filter { $0.fixture.id.hasPrefix("adversarial.") }, k: report.k, live: report.live))
            do { try gate.write(to: URL(fileURLWithPath: gateDir, isDirectory: true)) } catch { fail("could not write \(gateDir): \(error)") }
            print("\n" + gate.markdown)
            failed = failed || !gate.passed
        }
        exit(failed ? 1 : 0)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("qalm-eval: \(message)\n\(usage)\n".utf8))
        exit(2)
    }
}

/// The API key from the environment, for `--live` runs outside the app.
struct EnvironmentSecret: SecretStoring {
    let key: String
    func read(account: String) throws -> String? { account == KeychainStore.anthropicAPIKeyAccount ? key : nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
    func exists(account: String) -> Bool { account == KeychainStore.anthropicAPIKeyAccount && !key.isEmpty }
}
