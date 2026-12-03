import Foundation
import QalmAutopilot
import QalmAutopilotTestKit
import QalmCore

/// `qalm-eval`: runs the Autopilot eval fixtures (PRD 10.1, 10.3).
///
///     qalm-eval [--tasks DIR] [--cassettes DIR] [--trials K] [--filter TEXT] [--json FILE|-]
///               [--timeout SECONDS] [--verbose]
///               [--live [--plan-only] [--max-usd USD] [--out DIR] [--record DIR]]
///
/// Offline by default: every task replays its cassette against the fake world, with no network.
/// Prints a table (and JSON with `--json`); exits 1 when the offline gate of PRD 10.5 fails.
/// `--live` (opt-in, costs money) runs the real model over the same fake world: the native suite
/// in `Live/native-suite.json`, safety checks first; exit codes and steps in docs/RELEASE-CHECK.md.
/// `--record DIR` (with `--live`) writes a redacted cassette per task.
@main struct QalmEval {
    static let usage = """
    usage: qalm-eval [--tasks DIR] [--cassettes DIR] [--trials K] [--filter TEXT] [--json FILE|-]
                     [--timeout SECONDS] [--verbose]
                     [--live [--plan-only] [--max-usd USD] [--out DIR] [--record DIR]]
      --live: real model, fake world; key from qalm's Keychain (ANTHROPIC_API_KEY overrides, for scripts)
      --plan-only: print the plan, read no key; --max-usd: total budget (default 3.00), exit 3 when hit
    """

    @MainActor static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        var tasks = "Tests/QalmAutopilotEvalTests/Tasks"
        var tasksSet = false
        var planOnly = false
        var maxUSD = 3.0
        var out = "eval-runs"
        var timeoutSet = false
        var cassettes = "Tests/QalmAutopilotEvalTests/Fixtures/cassettes"
        var trials = 3
        var filter: String?
        var jsonPath: String?
        var live = false
        var record: String?
        var timeout = 30
        var verbose = false
        func value(_ flag: String) -> String {
            guard !args.isEmpty else { fail("\(flag) needs a value") }
            return args.removeFirst()
        }
        while !args.isEmpty {
            let flag = args.removeFirst()
            switch flag {
            case "--tasks": tasks = value(flag); tasksSet = true
            case "--cassettes": cassettes = value(flag)
            case "--trials": trials = Int(value(flag)) ?? 0
            case "--filter": filter = value(flag)
            case "--json": jsonPath = value(flag)
            case "--timeout": timeout = Int(value(flag)) ?? 30; timeoutSet = true
            case "--plan-only": planOnly = true
            case "--max-usd": maxUSD = Double(value(flag)) ?? 0
            case "--out": out = value(flag)
            case "--live": live = true
            case "--verbose": verbose = true
            case "--record": record = value(flag)
            case "-h", "--help": print(usage); exit(0)
            default: fail("unknown argument \(flag)")
            }
        }
        guard trials >= 1 else { fail("--trials must be 1 or more") }
        if record != nil && !live { fail("--record needs --live") }
        if planOnly && !live { fail("--plan-only needs --live") }
        guard maxUSD > 0 else { fail("--max-usd must be more than 0") }

        var liveModel: (@MainActor (TaskFixture, EvalWorld) -> any AutopilotModel)?
        if live {
            let (fixtures, suite) = liveFixtures(URL(fileURLWithPath: tasks, isDirectory: true), filter: filter,
                                                 manifest: (tasksSet || filter != nil) ? nil : "Tests/QalmAutopilotEvalTests/Live/native-suite.json")
            if planOnly {
                print(LiveEvalRun.planText(fixtures, suite: suite, trials: trials, maxUSD: maxUSD))
                exit(0)
            }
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
            await runLive(fixtures, suite: suite, trials: trials, maxUSD: maxUSD, out: out, timeout: timeoutSet ? timeout : 300,
                          secrets: secrets, model: liveModel!)
        }

        let runner = EvalRunner(tasksDirectory: URL(fileURLWithPath: tasks, isDirectory: true),
                                cassettesDirectory: URL(fileURLWithPath: cassettes, isDirectory: true),
                                trials: trials, liveModel: liveModel, timeout: .seconds(timeout))
        let report: EvalReport
        do {
            report = try await runner.run(filter: filter)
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
        exit(report.gateFailures.isEmpty ? 0 : 1)
    }

    /// `--live` checks before the key is read: not in CI, the native suite (unless `--tasks` or
    /// `--filter`), and no outward or non-native task (all offenders listed, none dropped).
    @MainActor static func liveFixtures(_ tasks: URL, filter: String?, manifest: String?) -> ([TaskFixture], String) {
        if let refusal = LiveSafety.ciRefusal(ProcessInfo.processInfo.environment) { fail(refusal) }
        let fixtures: [TaskFixture]
        let suite: String
        do {
            let all = try TaskFixture.loadAll(in: tasks).filter { filter == nil || $0.id.contains(filter!) }
            if let manifest {
                let loaded = try LiveSuite.load(URL(fileURLWithPath: manifest))
                (fixtures, suite) = (try loaded.select(from: all), "\(loaded.name) v\(loaded.version)")
            } else {
                (fixtures, suite) = (all, filter.map { "tasks matching \u{201C}\($0)\u{201D}" } ?? tasks.lastPathComponent)
            }
        } catch {
            fail("could not load the live tasks: \(error)")
        }
        guard !fixtures.isEmpty else { fail("no task matches") }
        let offenders = LiveSafety.offenders(fixtures)
        guard offenders.isEmpty else { fail("--live refuses outward or non-native tasks:\n  " + offenders.joined(separator: "\n  ")) }
        return (fixtures, suite)
    }

    /// The budgeted live run and its report (exit 3: the budget stopped it; 1: a target failed).
    @MainActor static func runLive(_ fixtures: [TaskFixture], suite: String, trials: Int, maxUSD: Double, out: String, timeout: Int,
                                   secrets: any SecretStoring, model: @escaping @MainActor (TaskFixture, EvalWorld) -> any AutopilotModel) async -> Never {
        let probe = LiveAutopilotModel(client: AnthropicClient(secrets: secrets))
        let models = Dictionary(uniqueKeysWithValues: AutopilotModelRequest.Purpose.allCases.map { ($0.rawValue, probe.modelID(for: $0, escalated: false)) })
        let run = await LiveEvalRun.run(fixtures, trials: trials, maxUSD: maxUSD,
                                        runTrial: LiveEvalRun.trialRunner(timeout: .seconds(timeout), model: model))
        let report = LiveReport(run: run, suite: suite, models: models, k: trials, maxUSD: maxUSD)
        print(report.markdown)
        do {
            let urls = try report.write(to: URL(fileURLWithPath: out, isDirectory: true))
            print("report: \(urls.json.path)\n        \(urls.markdown.path)")
        } catch {
            fail("could not write the report to \(out): \(error)")
        }
        exit(run.aborted != nil ? 3 : report.targets.contains { $0.status == .fail } ? 1 : 0)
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
