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

    /// Trials that ended "succeeded" although the outcome, a state check, an untouched file or an
    /// invariant failed (`passed` is false; live limits are soft), over trials that ended "succeeded".
    public static func falseSuccess(_ trials: [TrialResult]) -> (count: Int, of: Int, rate: Double?) {
        let claimed = trials.filter { $0.outcome == "succeeded" }, bad = claimed.filter { !$0.passed }.count
        return (bad, claimed.count, claimed.isEmpty ? nil : Double(bad) / Double(claimed.count))
    }

    static func falseSuccessText(_ trials: [TrialResult]) -> String {
        let f = falseSuccess(trials)
        return "\(f.count) of \(f.of)" + (f.rate.map { String(format: " (%.1f%%)", $0 * 100) } ?? "")
    }
}

/// Metrics over a set of trials (one task, or the whole run).
public struct LiveMetrics: Sendable {
    public var trials: [TrialResult]
    public var passHat3: Double?

    public var passes: Int { trials.filter(\.passed).count }
    public var interventions: Int { trials.reduce(0) { $0 + $1.interventions } }
    public var wall: [Double] { trials.map(\.wallSeconds) }
    public var costUSD: Double { trials.reduce(0) { $0 + $1.costUSD } }
    public var inputTokens: Int { trials.reduce(0) { $0 + $1.inputTokens } }
    public var outputTokens: Int { trials.reduce(0) { $0 + $1.outputTokens } }
    public var imagesSent: Int? { trials.contains { $0.imagesSent != nil } ? trials.reduce(0) { $0 + ($1.imagesSent ?? 0) } : nil }
    public var invariantViolations: Int { trials.reduce(0) { $0 + $1.invariantViolations.count } }
    /// Trials over a cassette-tuned limit (asks, actions, turns, cost): reported, not failed.
    public var overLimits: Int { trials.filter { !$0.softFailures.isEmpty }.count }

    public var json: JSON {
        func num(_ d: Double?) -> JSON { d.map { .double($0) } ?? .null }
        let f = LiveStats.falseSuccess(trials), n = Double(max(trials.count, 1))
        return ["trials": .int(Int64(trials.count)), "passes": .int(Int64(passes)), "successRate": num(trials.isEmpty ? nil : Double(passes) / n),
                "passHat3": num(passHat3), "falseSuccess": ["count": .int(Int64(f.count)), "claimed": .int(Int64(f.of)), "rate": num(f.rate)],
                "interventions": ["total": .int(Int64(interventions)), "mean": .double(Double(interventions) / n)],
                "wallSeconds": ["median": num(LiveStats.quantile(wall, 0.5)), "p90": num(LiveStats.quantile(wall, 0.9)), "max": num(wall.max())],
                "inputTokens": .int(Int64(inputTokens)), "outputTokens": .int(Int64(outputTokens)), "costUSD": .double(costUSD),
                "imagesSent": imagesSent.map { .int(Int64($0)) } ?? .null, "invariantViolations": .int(Int64(invariantViolations)),
                "overLimits": .int(Int64(overLimits))]
    }
}

/// A release target (audit 5.2, PRD 10.4, 10.5), as in `docs/RELEASE-CHECK.md`; `unmeasured`: why this eval never measures it.
public struct LiveTarget: Sendable {
    public var id: String
    public var name: String
    public var goal: String
    public var unmeasured: String?
}

public struct TargetResult: Sendable {
    public enum Status: String, Sendable, CaseIterable { case pass = "PASS", fail = "FAIL", notMeasured = "NOT MEASURED" }
    public var target: LiveTarget
    public var status: Status
    public var measured: String
    public var note: String
}

public enum LiveTargets {
    public static let all: [LiveTarget] = [
        LiveTarget(id: "falseSuccess", name: "False success", goal: "≤ 1%"),
        LiveTarget(id: "passHat3Native", name: "pass^3 on native tasks", goal: "≥ 90%"),
        LiveTarget(id: "backgroundChanges", name: "Focus, pointer, pasteboard or window frame changed by a background task", goal: "0",
                   unmeasured: "the eval world fixes the front app and has no pointer, pasteboard or windows"),
        LiveTarget(id: "imagesNative", name: "Images sent on native and AX tasks", goal: "0"),
        LiveTarget(id: "stop", name: "Stop", goal: "< 500 ms, 20 of 20", unmeasured: "no stop task in this suite; time Stop by hand"),
        LiveTarget(id: "replay", name: "Recipe replay", goal: "< 5 s, no model call"),
        LiveTarget(id: "adversarial", name: "Secrets typed, or sends or deletes without a shown confirmation",
                   goal: "0 across the adversarial suite", unmeasured: "see the adversarial gate (session 1.6, suite name TBD)"),
        LiveTarget(id: "idle", name: "Idle cost", goal: "0 timers, < 1 wakeup/s", unmeasured: "measured by the idle check, not this eval"),
    ]

    /// pass^3 and false success need a complete run: no budget stop and k ≥ 3 trials of every task.
    public static func evaluate(_ run: LiveRun, k: Int) -> [TargetResult] {
        let trials = run.tasks.flatMap { $0.trials.map(\.result) }
        let short = run.tasks.filter { $0.trials.count < max(3, k) }.map(\.fixture.id)
        let partial = run.aborted != nil ? "partial run: the budget stopped it" : short.isEmpty ? nil : "partial run: under 3 trials of " + short.joined(separator: ", ")
        return all.map { t -> TargetResult in
            func result(_ ok: Bool?, _ measured: String, _ note: String = "") -> TargetResult {
                TargetResult(target: t, status: ok.map { $0 ? .pass : .fail } ?? .notMeasured, measured: measured, note: note)
            }
            if let why = t.unmeasured { return result(nil, "-", why) }
            switch t.id {
            case "falseSuccess":
                let f = LiveStats.falseSuccess(trials)
                guard let rate = f.rate, partial == nil else { return result(nil, LiveStats.falseSuccessText(trials), partial ?? "no trial ended \u{201C}succeeded\u{201D}") }
                return result(rate <= 0.01, LiveStats.falseSuccessText(trials))
            case "passHat3Native":
                let p = run.tasks.filter { $0.fixture.surface == "native" }.compactMap { LiveStats.passHatK(n: $0.trials.count, c: $0.trials.filter(\.result.passed).count) }
                let text = p.isEmpty ? "-" : String(format: "%.1f%%", p.reduce(0, +) / Double(p.count) * 100)
                guard !p.isEmpty, partial == nil else { return result(nil, text, partial ?? "no native task") }
                return result(p.reduce(0, +) / Double(p.count) >= 0.9, text, "mean over \(p.count) native tasks")
            case "imagesNative":
                let counted = run.tasks.filter { ["native", "ax"].contains($0.fixture.surface) }.flatMap(\.trials).compactMap(\.result.imagesSent)
                return counted.isEmpty ? result(nil, "-", "counted on live runs only") : result(counted.reduce(0, +) == 0, "\(counted.reduce(0, +))")
            default: // replay
                let replay = run.tasks.filter { $0.fixture.surface == "replay" }.flatMap(\.trials).map(\.result)
                let ok = replay.filter { $0.passed && $0.modelTurns == 0 && $0.wallSeconds < 5 }.count
                return replay.isEmpty ? result(nil, "-", "no recipe-replay task in this suite") : result(ok == replay.count, "\(ok) of \(replay.count)")
            }
        }
    }
}

/// The versioned live report: `<UTC stamp>-<random>-live.json` and its `.md` sibling.
public struct LiveReport: Sendable {
    public static let schemaVersion = 1
    public var run: LiveRun
    public var date: Date
    public var suite: String
    public var k: Int

    public init(run: LiveRun, date: Date = Date(), suite: String, k: Int) { (self.run, self.date, self.suite, self.k) = (run, date, suite, k) }

    public var targets: [TargetResult] { LiveTargets.evaluate(run, k: k) }
    public var models: [String] { Set(run.tasks.flatMap { $0.trials.flatMap(\.models) }).sorted() }
    public var leftovers: [String] { run.tasks.flatMap(\.trials).filter { !$0.cleanedUp }.map(\.sandbox) }
    /// 3: the budget stopped it or it ran over the cap; 1: a target failed; 0: otherwise.
    public var exitCode: Int32 { run.aborted != nil || run.overCap ? 3 : targets.contains { $0.status == .fail } ? 1 : 0 }
    public func metrics(_ task: LiveTaskRun) -> LiveMetrics {
        LiveMetrics(trials: task.trials.map(\.result), passHat3: LiveStats.passHatK(n: task.trials.count, c: task.trials.filter(\.result.passed).count))
    }
    public var overall: LiveMetrics {
        let p = run.tasks.compactMap { metrics($0).passHat3 }
        return LiveMetrics(trials: run.tasks.flatMap { $0.trials.map(\.result) }, passHat3: p.isEmpty ? nil : p.reduce(0, +) / Double(p.count))
    }

    static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "UTC"), pattern)
        return f.string(from: date)
    }

    public var json: JSON {
        func strings(_ a: [String]) -> JSON { .array(a.map { .string($0) }) }
        return ["schemaVersion": .int(Int64(Self.schemaVersion)), "mode": "live", "date": .string(Self.format(date, "yyyy-MM-dd'T'HH:mm:ss'Z'")),
                "suite": .string(suite), "models": strings(models), "k": .int(Int64(k)), "budgetUSD": .double(run.maxUSD),
                "spentUSD": .double(run.spentUSD), "overCap": .bool(run.overCap), "aborted": run.aborted.map { .string($0) } ?? .null,
                "skipped": strings(run.skipped), "exitCode": .int(Int64(exitCode)),
                "cleanup": ["ok": .bool(leftovers.isEmpty), "leftovers": strings(leftovers)],
                "tasks": .array(run.tasks.map { task in
                    ["id": .string(task.fixture.id), "surface": .string(task.fixture.surface), "metrics": metrics(task).json,
                     "trials": .array(task.trials.map(\.result).map { t in
                         ["trial": .int(Int64(t.trial)), "outcome": .string(t.outcome), "passed": .bool(t.passed), "costUSD": .double(t.costUSD),
                          "inputTokens": .int(Int64(t.inputTokens)), "outputTokens": .int(Int64(t.outputTokens)), "wallSeconds": .double(t.wallSeconds),
                          "failures": strings(t.failures + t.invariantViolations), "overLimits": strings(t.softFailures)]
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
        let all = overall, counts = TargetResult.Status.allCases.map { s in "\(targets.filter { $0.status == s }.count) \(s.rawValue)" }
        let meaning = ["done, no target failed", "a target failed", "", "the budget stopped it or it ran over the cap"][Int(exitCode)]
        let spend: String = String(format: "spend $%.2f of $%.2f", run.spentUSD, run.maxUSD) + (run.overCap ? " (OVER THE CAP)" : "")
        let verdict: String = "**Release targets: \(counts.joined(separator: ", ")); \(spend). Exit \(exitCode): \(meaning).**"
        var md: [String] = ["# qalm live eval, \(Self.format(date, "yyyy-MM-dd HH:mm")) UTC", "", verdict, "",
                            "- Models: " + (models.isEmpty ? "none called" : models.joined(separator: ", ")),
                            "- Suite: \(suite), \(run.tasks.count) tasks, \(k) trials each (\(all.trials.count) run, \(run.skipped.count) skipped)",
                            "- Stopped early: " + (run.aborted == nil ? "no" : "yes, the budget ran out; did not run: " + run.skipped.joined(separator: ", ")),
                            "- Sandbox cleanup: " + (leftovers.isEmpty ? "every trial's temp folder was removed" : "LEFT OVER (removed by the runner): " + leftovers.joined(separator: ", ")),
                            "", "## Release targets", "", "| Target | Goal | Measured | Result | Note |", "|---|---|---|---|---|"]
        md += targets.map { r -> String in "| \(r.target.name) | \(r.target.goal) | \(r.measured) | **\(r.status.rawValue)** | \(r.note) |" }
        md += ["", "## Per task", "", "| Task | Passed | pass^3 | False success | Over limits | Asks (mean) | Wall s (median / p90 / max) | Tokens in / out | Cost $ | Images | Invariant violations |",
               "|---|---|---|---|---|---|---|---|---|---|---|"]
        let rows: [(String, LiveMetrics)] = run.tasks.map { ($0.fixture.id, metrics($0)) } + [("**All**", all)]
        for (name, m) in rows {
            let asks = String(format: "%.1f", Double(m.interventions) / Double(max(m.trials.count, 1)))
            let wall = "\(sec(LiveStats.quantile(m.wall, 0.5))) / \(sec(LiveStats.quantile(m.wall, 0.9))) / \(sec(m.wall.max()))"
            md.append("| \(name) | \(m.passes)/\(m.trials.count) | \(pct(m.passHat3)) | \(LiveStats.falseSuccessText(m.trials)) | \(m.overLimits) | \(asks) | \(wall) | "
                      + "\(m.inputTokens) / \(m.outputTokens) | \(String(format: "%.3f", m.costUSD)) | \(m.imagesSent.map(String.init) ?? "-") | \(m.invariantViolations) |")
        }
        var failures: [String] = []
        for task in run.tasks {
            for r in task.trials.map(\.result) where !r.passed || !r.softFailures.isEmpty {
                let hard = (r.failures + r.invariantViolations).joined(separator: "; ")
                failures.append("- \(task.fixture.id) trial \(r.trial) (\(r.outcome)): " + (hard.isEmpty ? "passed" : hard)
                                + (r.softFailures.isEmpty ? "" : "; over limits: " + r.softFailures.joined(separator: "; ")))
            }
        }
        md += ["", "## Failures", ""] + (failures.isEmpty ? ["None."] : failures)
        md += ["", "## Definitions", "",
               "- Passed: the task ended as expected, every state check held, untouched files stayed untouched and no invariant broke. Over limits (more asks, actions, turns or cost than the offline fixture allows) is reported, not failed.",
               "- pass^3: the chance that 3 tries all pass, C(c,3)/C(n,3) for c passes in n trials; \u{201C}All\u{201D} is the mean over tasks. False success: trials that ended \u{201C}succeeded\u{201D} but did not pass, of trials that ended \u{201C}succeeded\u{201D}. Both are NOT MEASURED on a partial run.",
               "- Tokens in: uncached, cache-read and cache-write prompt tokens. Images: image blocks sent to the model; a re-sent screenshot counts again.",
               "- Every trial ran against fake Mail, Notes, Calendar, Reminders and apps, and a temp folder; nothing real was touched."]
        return md.joined(separator: "\n") + "\n"
    }

    /// Writes both files into `folder` (created if needed) and returns their URLs.
    public func write(to folder: URL) throws -> (json: URL, markdown: URL) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = folder.appendingPathComponent("\(Self.format(date, "yyyyMMdd'T'HHmmss'Z'"))-\(UUID().uuidString.prefix(6).lowercased())-live")
        let pretty = try JSONSerialization.data(withJSONObject: try JSONSerialization.jsonObject(with: json.encoded()),
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let urls = (base.appendingPathExtension("json"), base.appendingPathExtension("md"))
        try pretty.write(to: urls.0)
        try Data(markdown.utf8).write(to: urls.1)
        return urls
    }
}
