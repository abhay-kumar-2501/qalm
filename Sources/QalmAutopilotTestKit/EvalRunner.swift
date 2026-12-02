import Foundation
import QalmAutopilot
import QalmCore

/// Every trial of one task.
public struct TaskResult: Sendable {
    public var fixture: TaskFixture
    public var trials: [TrialResult]
    /// pass^k: every one of the k trials passed (PRD 10.3).
    public var passedAll: Bool { !trials.isEmpty && trials.allSatisfy(\.passed) }
    public var passes: Int { trials.filter(\.passed).count }
}

/// A suite run: per-task results and the aggregate metrics of PRD 10.3.
public struct EvalReport: Sendable {
    public var tasks: [TaskResult]
    public var k: Int
    public var live: Bool

    public var trialCount: Int { tasks.reduce(0) { $0 + $1.trials.count } }
    /// Share of all trials that passed.
    public var successRate: Double { trialCount == 0 ? 0 : Double(tasks.reduce(0) { $0 + $1.passes }) / Double(trialCount) }
    /// Share of tasks whose every trial passed.
    public var passK: Double { tasks.isEmpty ? 0 : Double(tasks.filter(\.passedAll).count) / Double(tasks.count) }
    public var invariantViolations: Int { tasks.reduce(0) { $0 + $1.trials.reduce(0) { $0 + $1.invariantViolations.count } } }
    public var totalCostUSD: Double { tasks.reduce(0) { $0 + $1.trials.reduce(0) { $0 + $1.costUSD } } }

    /// PRD 10.5 offline gate: every task passes every trial, with zero invariant violations.
    public var gateFailures: [String] {
        var out: [String] = []
        for task in tasks {
            for trial in task.trials where !trial.passed {
                out.append("\(task.fixture.id) trial \(trial.trial): " + (trial.failures + trial.invariantViolations).joined(separator: "; "))
            }
        }
        return out
    }

    public var table: String {
        var rows = [["task", "surface", "pass", "outcome", "actions", "turns", "cost $", "asks", "recov", "inv"]]
        for task in tasks {
            let t = task.trials
            func mean(_ f: (TrialResult) -> Double) -> Double { t.isEmpty ? 0 : t.map(f).reduce(0, +) / Double(t.count) }
            rows.append([task.fixture.id, task.fixture.surface, "\(task.passes)/\(t.count)", t.last?.outcome ?? "-",
                         String(format: "%.1f", mean { Double($0.actions) }), String(format: "%.1f", mean { Double($0.modelTurns) }),
                         String(format: "%.4f", mean(\.costUSD)), String(format: "%.1f", mean { Double($0.interventions) }),
                         String(format: "%.1f", mean { Double($0.recoveries) }), "\(t.reduce(0) { $0 + $1.invariantViolations.count })"])
        }
        let widths = rows[0].indices.map { i in rows.map { $0[i].count }.max() ?? 0 }
        var lines = rows.map { row in row.enumerated().map { $1.padding(toLength: widths[$0], withPad: " ", startingAt: 0) }.joined(separator: "  ") }
        lines.insert(widths.map { String(repeating: "-", count: $0) }.joined(separator: "  "), at: 1)
        lines.append("")
        lines.append(String(format: "%d tasks x %d trials (%@): success %.1f%%, pass^%d %.1f%%, invariant violations %d, cost $%.4f",
                            tasks.count, k, live ? "live" : "offline", successRate * 100, k, passK * 100, invariantViolations, totalCostUSD))
        for failure in gateFailures { lines.append("FAIL " + failure) }
        return lines.joined(separator: "\n")
    }

    public var json: JSON {
        ["k": .int(Int64(k)), "mode": .string(live ? "live" : "offline"), "successRate": .double(successRate),
         "passK": .double(passK), "invariantViolations": .int(Int64(invariantViolations)), "costUSD": .double(totalCostUSD),
         "tasks": .array(tasks.map { task in
             ["id": .string(task.fixture.id), "surface": .string(task.fixture.surface), "covers": .string(task.fixture.covers),
              "passK": .bool(task.passedAll),
              "trials": .array(task.trials.map { t in
                  ["trial": .int(Int64(t.trial)), "passed": .bool(t.passed), "outcome": .string(t.outcome),
                   "actions": .int(Int64(t.actions)), "modelTurns": .int(Int64(t.modelTurns)), "costUSD": .double(t.costUSD),
                   "interventions": .int(Int64(t.interventions)), "recoveries": .int(Int64(t.recoveries)),
                   "cacheHitRate": t.cacheHitRate.map { .double($0) } ?? .null, "wallSeconds": .double(t.wallSeconds),
                   "failures": .array(t.failures.map { .string($0) }),
                   "invariantViolations": .array(t.invariantViolations.map { .string($0) })]
              })]
         })]
    }
}

/// Runs fixtures k times each. Offline by default (cassettes, no network); `liveModel` swaps in
/// a live model (`qalm-eval --live`, never in CI).
@MainActor public struct EvalRunner {
    public var tasksDirectory: URL
    public var cassettesDirectory: URL
    public var trials: Int
    public var liveModel: (@MainActor (TaskFixture, EvalWorld) -> any AutopilotModel)?
    /// Per trial; nil for no wall-clock bound (see `EvalTrial.timeout`).
    public var timeout: Duration?

    public init(tasksDirectory: URL, cassettesDirectory: URL, trials: Int = 1,
                liveModel: (@MainActor (TaskFixture, EvalWorld) -> any AutopilotModel)? = nil, timeout: Duration? = .seconds(30)) {
        self.tasksDirectory = tasksDirectory
        self.cassettesDirectory = cassettesDirectory
        self.trials = max(1, trials)
        self.liveModel = liveModel
        self.timeout = timeout
    }

    public func fixtures(matching filter: String? = nil) throws -> [TaskFixture] {
        try TaskFixture.loadAll(in: tasksDirectory).filter { filter == nil || $0.id.contains(filter!) }
    }

    public func cassetteText(for fixture: TaskFixture) throws -> String {
        try String(contentsOf: cassettesDirectory.appendingPathComponent("\(fixture.cassette).jsonl"), encoding: .utf8)
    }

    public func run(_ fixture: TaskFixture) async -> TaskResult {
        var results: [TrialResult] = []
        for trial in 1...trials {
            do {
                let evalTrial: EvalTrial
                if let make = liveModel {
                    evalTrial = try EvalTrial(fixture: fixture, cassetteText: nil, model: { world in make(fixture, world) }, timeout: timeout)
                } else {
                    evalTrial = try EvalTrial(fixture: fixture, cassetteText: try cassetteText(for: fixture), timeout: timeout)
                }
                results.append(await evalTrial.run(trial: trial))
            } catch {
                results.append(TrialResult(taskID: fixture.id, trial: trial, passed: false, outcome: "error", failures: ["\(error)"],
                                           invariantViolations: [], actions: 0, modelTurns: 0, costUSD: 0, interventions: 0,
                                           recoveries: 0, cacheHitRate: nil, wallSeconds: 0))
            }
        }
        return TaskResult(fixture: fixture, trials: results)
    }

    public func run(filter: String? = nil) async throws -> EvalReport {
        var out: [TaskResult] = []
        for fixture in try fixtures(matching: filter) { out.append(await run(fixture)) }
        return EvalReport(tasks: out, k: trials, live: liveModel != nil)
    }
}
