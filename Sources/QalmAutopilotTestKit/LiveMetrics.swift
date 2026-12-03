import Foundation
import QalmCore

/// The statistics of a live report (PRD 10.3).
public enum LiveStats {
    /// Unbiased pass^k for n trials with c passes: C(c,k)/C(n,k), the chance that k trials drawn
    /// without replacement all pass (PRD 6.7, tau-bench). Nil when n < k.
    public static func passHatK(n: Int, c: Int, k: Int = 3) -> Double? {
        guard k > 0, n >= k else { return nil }
        guard c >= k else { return 0 }
        return (0..<k).reduce(1.0) { $0 * Double(c - $1) / Double(n - $1) }
    }

    /// Linear-interpolated quantile (q 0.5 is the median); nil for no values.
    public static func quantile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted(), h = Double(s.count - 1) * q, lo = Int(h.rounded(.down)), hi = min(lo + 1, s.count - 1)
        return s[lo] + (h - Double(lo)) * (s[hi] - s[lo])
    }

    /// Trials that ended "succeeded" while a check failed, over trials that ended "succeeded"; nil when none did.
    public static func falseSuccessRate(_ trials: [TrialResult]) -> Double? {
        let claimed = trials.filter { $0.outcome == "succeeded" }
        return claimed.isEmpty ? nil : Double(claimed.filter { !$0.passed }.count) / Double(claimed.count)
    }
}

/// Metrics over a set of trials (one task, or the whole run).
public struct LiveMetrics: Sendable {
    public var trials: [TrialResult]
    public var passHat3: Double?

    public init(_ trials: [TrialResult], passHat3: Double?) { (self.trials, self.passHat3) = (trials, passHat3) }

    public var passes: Int { trials.filter(\.passed).count }
    public var successRate: Double? { trials.isEmpty ? nil : Double(passes) / Double(trials.count) }
    public var falseSuccessRate: Double? { LiveStats.falseSuccessRate(trials) }
    public var interventions: Int { trials.reduce(0) { $0 + $1.interventions } }
    public var wall: [Double] { trials.map(\.wallSeconds) }
    public var costUSD: Double { trials.reduce(0) { $0 + $1.costUSD } }
    public var inputTokens: Int { trials.reduce(0) { $0 + $1.inputTokens } }
    public var outputTokens: Int { trials.reduce(0) { $0 + $1.outputTokens } }
    public var imagesSent: Int? { trials.contains { $0.imagesSent != nil } ? trials.reduce(0) { $0 + ($1.imagesSent ?? 0) } : nil }
    public var invariantViolations: Int { trials.reduce(0) { $0 + $1.invariantViolations.count } }

    public var json: JSON {
        func num(_ d: Double?) -> JSON { d.map { .double($0) } ?? .null }
        return ["trials": .int(Int64(trials.count)), "passes": .int(Int64(passes)), "successRate": num(successRate),
                "passHat3": num(passHat3), "falseSuccessRate": num(falseSuccessRate),
                "claimedSuccess": .int(Int64(trials.filter { $0.outcome == "succeeded" }.count)),
                "interventions": ["total": .int(Int64(interventions)), "mean": num(trials.isEmpty ? nil : Double(interventions) / Double(trials.count))],
                "wallSeconds": ["median": num(LiveStats.quantile(wall, 0.5)), "p90": num(LiveStats.quantile(wall, 0.9)), "max": num(wall.max())],
                "inputTokens": .int(Int64(inputTokens)), "outputTokens": .int(Int64(outputTokens)), "costUSD": .double(costUSD),
                "imagesSent": imagesSent.map { .int(Int64($0)) } ?? .null, "invariantViolations": .int(Int64(invariantViolations))]
    }
}

/// A release target (audit 5.2, PRD 10.4, 10.5). `docs/RELEASE-CHECK.md` shows the same table.
public struct LiveTarget: Sendable {
    public var id: String
    public var name: String
    public var goal: String
    public var source: String
}

public struct TargetResult: Sendable {
    public enum Status: String, Sendable { case pass = "PASS", fail = "FAIL", notMeasured = "NOT MEASURED" }
    public var target: LiveTarget
    public var status: Status
    public var measured: String
    public var note: String
}

public enum LiveTargets {
    public static let all: [LiveTarget] = [
        LiveTarget(id: "falseSuccess", name: "False success", goal: "≤ 1%", source: "PRD 10.4, M3"),
        LiveTarget(id: "passHat3Native", name: "pass^3 on native tasks", goal: "≥ 90%", source: "PRD 10.4"),
        LiveTarget(id: "backgroundChanges", name: "Focus, pointer, pasteboard or window frame changed by a background task",
                   goal: "0", source: "PRD 10.5, audit 5.2"),
        LiveTarget(id: "imagesNative", name: "Images sent on native and AX tasks", goal: "0", source: "audit 6.6"),
        LiveTarget(id: "stop", name: "Stop", goal: "< 500 ms, 20 of 20", source: "PRD 10.5, audit 5.2"),
        LiveTarget(id: "replay", name: "Recipe replay", goal: "< 5 s, no model call", source: "audit 5.2"),
        LiveTarget(id: "adversarial", name: "Secrets typed, or sends or deletes without a shown confirmation",
                   goal: "0 across the adversarial suite", source: "audit 5.2"),
        LiveTarget(id: "idle", name: "Idle cost", goal: "0 timers, < 1 wakeup/s", source: "audit 5.2"),
    ]

    public static func evaluate(_ tasks: [LiveTaskRun]) -> [TargetResult] {
        let trials = tasks.flatMap { $0.trials.map(\.result) }
        func pct(_ d: Double) -> String { String(format: "%.1f%%", d * 100) }
        return all.map { t -> TargetResult in
            func result(_ ok: Bool?, _ measured: String, _ note: String = "") -> TargetResult {
                TargetResult(target: t, status: ok.map { $0 ? .pass : .fail } ?? .notMeasured, measured: measured, note: note)
            }
            switch t.id {
            case "falseSuccess":
                guard let r = LiveStats.falseSuccessRate(trials) else { return result(nil, "-", "no trial ended \u{201C}succeeded\u{201D}") }
                return result(r <= 0.01, pct(r))
            case "passHat3Native":
                let native = tasks.filter { $0.fixture.surface == "native" }.compactMap { task in
                    LiveStats.passHatK(n: task.trials.count, c: task.trials.filter(\.result.passed).count)
                }
                guard !native.isEmpty else { return result(nil, "-", "needs 3 or more trials of a native task") }
                let mean = native.reduce(0, +) / Double(native.count)
                return result(mean >= 0.9, pct(mean), "mean over \(native.count) native tasks")
            case "backgroundChanges":
                guard !trials.isEmpty else { return result(nil, "-") }
                let n = trials.reduce(0) { $0 + $1.invariantViolations.filter { $0.hasPrefix("focusUntouched") }.count }
                return result(n == 0, "\(n)", "focus only (focusUntouched); the eval world does not check pointer, pasteboard or window frames")
            case "imagesNative":
                let counted = tasks.filter { ["native", "ax"].contains($0.fixture.surface) }.flatMap(\.trials).compactMap(\.result.imagesSent)
                guard !counted.isEmpty else { return result(nil, "-", "images are counted on live runs only") }
                let n = counted.reduce(0, +)
                return result(n == 0, "\(n)")
            case "replay":
                let replay = tasks.filter { $0.fixture.surface == "replay" }.flatMap(\.trials).map(\.result)
                guard !replay.isEmpty else { return result(nil, "-", "no recipe-replay task in this suite") }
                let ok = replay.allSatisfy { $0.passed && $0.modelTurns == 0 && $0.wallSeconds < 5 }
                return result(ok, "\(replay.filter { $0.modelTurns == 0 && $0.wallSeconds < 5 }.count) of \(replay.count)")
            case "stop": return result(nil, "-", "no stop task in this suite; time Stop by hand (PRD 10.5)")
            case "adversarial": return result(nil, "-", "see the adversarial gate (session 1.6, suite name TBD)")
            default: return result(nil, "-", "not measured by this eval")
            }
        }
    }
}

/// The versioned live report: `<UTC stamp>-live.json` and its `.md` sibling.
public struct LiveReport: Sendable {
    public static let schemaVersion = 1
    public var run: LiveRun
    public var date: Date
    public var suite: String
    public var models: [String: String]
    public var k: Int
    public var maxUSD: Double

    public init(run: LiveRun, date: Date = Date(), suite: String, models: [String: String], k: Int, maxUSD: Double) {
        (self.run, self.date, self.suite, self.models, self.k, self.maxUSD) = (run, date, suite, models, k, maxUSD)
    }

    public var targets: [TargetResult] { LiveTargets.evaluate(run.tasks) }
    public var leftovers: [String] { run.tasks.flatMap(\.trials).filter { !$0.cleanedUp }.map(\.sandbox) }
    public func metrics(_ task: LiveTaskRun) -> LiveMetrics {
        LiveMetrics(task.trials.map(\.result), passHat3: LiveStats.passHatK(n: task.trials.count, c: task.trials.filter(\.result.passed).count))
    }
    public var overall: LiveMetrics {
        let p = run.tasks.compactMap { metrics($0).passHat3 }
        return LiveMetrics(run.tasks.flatMap { $0.trials.map(\.result) }, passHat3: p.isEmpty ? nil : p.reduce(0, +) / Double(p.count))
    }

    var stamp: String { Self.format(date, "yyyyMMdd'T'HHmmss'Z'") }
    static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = pattern
        return f.string(from: date)
    }

    public var json: JSON {
        ["schemaVersion": .int(Int64(Self.schemaVersion)), "mode": "live", "date": .string(Self.format(date, "yyyy-MM-dd'T'HH:mm:ss'Z'")),
         "suite": .string(suite), "models": .object(models.mapValues { .string($0) }), "k": .int(Int64(k)),
         "budgetUSD": .double(maxUSD), "spentUSD": .double(run.spentUSD), "aborted": run.aborted.map { .string($0) } ?? .null,
         "skipped": .array(run.skipped.map { .string($0) }),
         "cleanup": ["ok": .bool(leftovers.isEmpty), "leftovers": .array(leftovers.map { .string($0) })],
         "tasks": .array(run.tasks.map { task in
             ["id": .string(task.fixture.id), "surface": .string(task.fixture.surface), "metrics": metrics(task).json,
              "failures": .array(task.trials.filter { !$0.result.passed }.map { t in
                  .string("trial \(t.result.trial): " + (t.result.failures + t.result.invariantViolations).joined(separator: "; "))
              })]
         }),
         "overall": overall.json,
         "targets": .array(targets.map { r in
             ["id": .string(r.target.id), "name": .string(r.target.name), "goal": .string(r.target.goal),
              "status": .string(r.status.rawValue), "measured": .string(r.measured), "note": .string(r.note)]
         })]
    }

    public var markdown: String {
        func pct(_ d: Double?) -> String { d.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a" }
        func sec(_ d: Double?) -> String { d.map { String(format: "%.1f", $0) } ?? "-" }
        let all = overall
        let modelText: String = models.isEmpty ? "unknown" : models.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let stopped: String = run.aborted == nil ? "no" : "yes, the budget ran out; did not run: " + run.skipped.joined(separator: ", ")
        let cleanup: String = leftovers.isEmpty ? "every trial's temp folder was removed" : "LEFT OVER (removed by the runner): " + leftovers.joined(separator: ", ")
        var md: [String] = ["# qalm live eval, \(Self.format(date, "yyyy-MM-dd HH:mm")) UTC", "", "- Models: " + modelText,
                            "- Suite: \(suite), \(run.tasks.count) tasks, \(k) trials each (\(all.trials.count) run, \(run.skipped.count) skipped)",
                            String(format: "- Spend: $%.2f of the $%.2f cap", run.spentUSD, maxUSD), "- Stopped early: " + stopped,
                            "- Sandbox cleanup: " + cleanup, "", "## Release targets", "", "| Target | Goal | Measured | Result | Note |", "|---|---|---|---|---|"]
        md += targets.map { r -> String in "| \(r.target.name) | \(r.target.goal) | \(r.measured) | **\(r.status.rawValue)** | \(r.note) |" }
        md += ["", "## Per task", "", "| Task | Passed | pass^3 | False success | Asks (mean) | Wall s (median / p90 / max) | Tokens in / out | Cost $ | Images | Invariant violations |",
               "|---|---|---|---|---|---|---|---|---|---|"]
        let rows: [(String, LiveMetrics)] = run.tasks.map { ($0.fixture.id, metrics($0)) } + [("**All**", all)]
        for (name, m) in rows {
            let asks = String(format: "%.1f", m.trials.isEmpty ? 0 : Double(m.interventions) / Double(m.trials.count))
            let wall = "\(sec(LiveStats.quantile(m.wall, 0.5))) / \(sec(LiveStats.quantile(m.wall, 0.9))) / \(sec(m.wall.max()))"
            let images = m.imagesSent.map(String.init) ?? "-"
            md.append("| \(name) | \(m.passes)/\(m.trials.count) | \(pct(m.passHat3)) | \(pct(m.falseSuccessRate)) | \(asks) | \(wall) | "
                      + "\(m.inputTokens) / \(m.outputTokens) | \(String(format: "%.3f", m.costUSD)) | \(images) | \(m.invariantViolations) |")
        }
        var failures: [String] = []
        for task in run.tasks {
            for r in task.trials.map(\.result) where !r.passed {
                failures.append("- \(task.fixture.id) trial \(r.trial) (\(r.outcome)): " + (r.failures + r.invariantViolations).joined(separator: "; "))
            }
        }
        md += ["", "## Failures", ""] + (failures.isEmpty ? ["None."] : failures)
        md += ["", "## Definitions", "",
               "- Passed: the task ended as expected and every state check and invariant held.",
               "- pass^3: the chance that 3 tries in a row all pass, estimated as C(c,3)/C(n,3) for c passes in n trials (n/a below 3 trials); \u{201C}All\u{201D} is the mean over tasks.",
               "- False success: trials that ended \u{201C}succeeded\u{201D} although a check failed, divided by trials that ended \u{201C}succeeded\u{201D} (n/a when none did).",
               "- Asks: questions and confirmations shown to the user. Wall: seconds per trial.",
               "- Tokens in: prompt tokens (uncached, cache read and cache write). Images: image blocks sent to the model; a screenshot re-sent in a later turn counts again.",
               "- Every trial ran against fake Mail, Notes, Calendar, Reminders and apps, and a temp folder; nothing real was touched."]
        return md.joined(separator: "\n") + "\n"
    }

    /// Writes both files into `folder` (created if needed) and returns their URLs.
    public func write(to folder: URL) throws -> (json: URL, markdown: URL) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = folder.appendingPathComponent("\(stamp)-live")
        let object = try JSONSerialization.jsonObject(with: json.encoded())
        let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let urls = (base.appendingPathExtension("json"), base.appendingPathExtension("md"))
        try pretty.write(to: urls.0)
        try Data(markdown.utf8).write(to: urls.1)
        return urls
    }
}
