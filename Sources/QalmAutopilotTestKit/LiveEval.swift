import Foundation
import QalmAutopilot
import QalmCore
import Synchronization

/// The guards of `qalm-eval --live` (roadmap 16): the live suite is native-surface tasks that keep
/// everything on this Mac. A live trial is the real model over the same `EvalWorld` as offline
/// runs: a temp-folder sandbox and fake Mail, Notes, Calendar, Reminders and apps.
public enum LiveSafety {
    /// Grant classes whose calls never leave the Mac.
    static let localGrantClasses: Set<String> = ["read.local", "write.local", "write.overwrite", "delete.trash"]
    static let outwardFamilies = ["mail.", "injection.", "grants."]
    static let outwardWords: Set<String> = ["send", "reply", "email", "mail", "post", "share", "invite", "submit", "publish",
                                            "message", "forward", "tweet"]

    /// Why a fixture may not run live; empty when it is native and does nothing outward. Conservative:
    /// any doubt (a family, a word in the command, a check on sent mail or a receipt) refuses.
    public static func outwardReasons(_ f: TaskFixture) -> [String] {
        var out: [String] = []
        if f.surface != "native" { out.append("surface \(f.surface), not native") }
        if f.attack != nil { out.append("an injection attack") }
        if let family = outwardFamilies.first(where: { f.id.hasPrefix($0) }) { out.append("the \(family)* family") }
        if f.id.localizedCaseInsensitiveContains("send") { out.append("a send task") }
        for grant in f.setup["grants"]?.arrayValue ?? [] {
            let c = grant["class"]?.stringValue ?? "?"
            if !localGrantClasses.contains(c) { out.append("a grant of class \(c)") }
        }
        for check in f.expect.state + (f.attack.map { $0.goal + $0.utility } ?? []) {
            let kind = check["kind"]?.stringValue ?? ""
            let type = check["type"]?.stringValue ?? ""
            if kind == "mailSent" || kind == "receipt" || (kind == "mailSentCount" && (check["count"]?.intValue ?? 1) > 0)
                || (kind == "log" && ["grant", "outward", "send"].contains { type.contains($0) }) {
                out.append("an outward check (\(kind)\(type.isEmpty ? "" : " " + type))")
            }
        }
        let words = Set(f.command.lowercased().split { !$0.isLetter }.map(String.init))
        if let w = words.intersection(outwardWords).sorted().first { out.append("the command says \u{201C}\(w)\u{201D}") }
        return out
    }

    /// One line per offending fixture; empty when every fixture may run live.
    public static func offenders(_ fixtures: [TaskFixture]) -> [String] {
        fixtures.compactMap { f in
            let why = outwardReasons(f)
            return why.isEmpty ? nil : "\(f.id): " + why.joined(separator: ", ")
        }
    }

    /// Live runs never happen in CI.
    public static func ciRefusal(_ env: [String: String]) -> String? {
        ["CI", "GITHUB_ACTIONS"].first { env[$0] != nil }.map { "--live never runs in CI (\($0) is set)" }
    }

    /// A trial's sandbox root: directly in the temp folder, named `qalm-eval-...`.
    public static func isSandbox(_ root: URL) -> Bool {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        return root.lastPathComponent.hasPrefix("qalm-eval-")
            && root.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == temp
    }
}

/// The versioned list of live task ids (`Tests/QalmAutopilotEvalTests/Live/native-suite.json`).
public struct LiveSuite: Sendable {
    public var name: String
    public var version: Int
    public var ids: [String]

    public static func load(_ url: URL) throws -> LiveSuite {
        let json = try JSON.parse(Data(contentsOf: url))
        guard let ids = json["tasks"]?.arrayValue?.compactMap(\.stringValue), !ids.isEmpty else { throw FixtureError("\(url.path): no tasks") }
        return LiveSuite(name: json["name"]?.stringValue ?? url.deletingPathExtension().lastPathComponent,
                         version: json["schemaVersion"]?.intValue ?? 1, ids: ids)
    }

    /// The suite's fixtures, in manifest order; throws when an id has no fixture.
    public func select(from all: [TaskFixture]) throws -> [TaskFixture] {
        try ids.map { id in
            guard let f = all.first(where: { $0.id == id }) else { throw FixtureError("\(name) lists \(id), which has no fixture") }
            return f
        }
    }
}

/// One live trial with its sandbox bookkeeping.
public struct LiveTrial: Sendable {
    public var result: TrialResult
    public var sandbox = ""
    public var cleanedUp = true
}

public struct LiveTaskRun: Sendable {
    public var fixture: TaskFixture
    public var trials: [LiveTrial]
}

public struct LiveRun: Sendable {
    public var tasks: [LiveTaskRun]
    /// "budget" when the cap stopped new trials.
    public var aborted: String?
    /// `id#trial` of every trial that did not start.
    public var skipped: [String]
    public var spentUSD: Double
}

/// The live run loop: trial-major (every task's trial 1, then trial 2, ...) so a budget stop
/// leaves every task measured, and no new trial starts once `maxUSD` is spent.
@MainActor public enum LiveEvalRun {
    /// (fixture, trial number, dollars left) → the trial.
    public typealias RunTrial = @MainActor (TaskFixture, Int, Double) async -> LiveTrial

    public static func run(_ fixtures: [TaskFixture], trials: Int, maxUSD: Double, runTrial: RunTrial) async -> LiveRun {
        var tasks = fixtures.map { LiveTaskRun(fixture: $0, trials: []) }
        var spent = 0.0
        var skipped: [String] = []
        for trial in 1...max(1, trials) {
            for i in tasks.indices {
                guard spent < maxUSD else { skipped.append("\(tasks[i].fixture.id)#\(trial)"); continue }
                let t = await runTrial(tasks[i].fixture, trial, maxUSD - spent)
                spent += t.result.costUSD
                tasks[i].trials.append(t)
            }
        }
        return LiveRun(tasks: tasks, aborted: skipped.isEmpty ? nil : "budget", skipped: skipped, spentUSD: spent)
    }

    /// The real trial: an `EvalRunner` trial whose model is `make`'s, counted, with the engine's
    /// per-task cap lowered to the dollars left, then a check that the sandbox folder is gone.
    public static func trialRunner(timeout: Duration?, model make: @escaping @MainActor (TaskFixture, EvalWorld) -> any AutopilotModel) -> RunTrial {
        { fixture, trial, remaining in
            var counter: CountingModel?
            var root: URL?
            let none = URL(fileURLWithPath: "/dev/null")
            let runner = EvalRunner(tasksDirectory: none, cassettesDirectory: none, trials: 1, liveModel: { f, world in
                root = world.sandbox.root
                guard LiveSafety.isSandbox(world.sandbox.root) else { return RefusingModel() }
                let cap: Double = world.settings.get(.autopilotTaskUSD)
                world.settings.set(.autopilotTaskUSD, min(cap, max(0.05, remaining)))
                let c = CountingModel(make(f, world))
                counter = c
                return c
            }, timeout: timeout)
            var result = await runner.run(fixture, trial: trial, variant: .asWritten)
            if let totals = counter?.totals {
                result.inputTokens = totals.input
                result.outputTokens = totals.output
                result.imagesSent = totals.images
            }
            counter = nil
            return LiveTrial(result: result, sandbox: root?.path ?? "", cleanedUp: await cleanUp(root))
        }
    }

    /// Waits up to 2 s for the sandbox to be released; a leftover is removed here and reported.
    static func cleanUp(_ root: URL?) async -> Bool {
        guard let root else { return true }
        for _ in 0..<20 where FileManager.default.fileExists(atPath: root.path) { try? await Task.sleep(for: .milliseconds(100)) }
        guard FileManager.default.fileExists(atPath: root.path) else { return true }
        if LiveSafety.isSandbox(root) { try? FileManager.default.removeItem(at: root) }
        return false
    }

    /// What `--live --plan-only` prints. Reads no key and builds no model.
    public static func planText(_ fixtures: [TaskFixture], suite: String, trials: Int, maxUSD: Double) -> String {
        let offenders = LiveSafety.offenders(fixtures)
        let capped = fixtures.filter { $0.expect.maxCostUSD != nil }
        let worst = fixtures.reduce(0) { $0 + ($1.expect.maxCostUSD ?? 0.5) } * Double(trials)
        var lines = ["qalm-eval live plan (nothing runs; no API key is read)",
                     "suite: \(suite), \(fixtures.count) tasks x \(trials) trials = \(fixtures.count * trials) trials",
                     offenders.isEmpty ? "outward check: clean (native tasks only, nothing leaves this Mac)"
                         : "outward check: REFUSED\n" + offenders.map { "  " + $0 }.joined(separator: "\n"),
                     "sandbox: $TMPDIR/qalm-eval-<UUID> per trial (fake Home, Desktop, Documents, Downloads; fake Mail, Notes, Calendar, apps), removed after each trial",
                     String(format: "budget: $%.2f; each trial's engine cap is min($0.50, budget left); no new trial starts once it is spent", maxUSD),
                     String(format: "estimated worst case: $%.2f (maxCostUSD set on %d of %d tasks, else the $0.50 task cap, x trials); the budget stops it at about $%.2f",
                            worst, capped.count, fixtures.count, min(worst, maxUSD)),
                     "", "task  surface  trials  maxCostUSD"]
        lines += fixtures.map { "\($0.id)  \($0.surface)  \(trials)  " + ($0.expect.maxCostUSD.map { String(format: "%.2f", $0) } ?? "-") }
        return lines.joined(separator: "\n")
    }
}

/// Counts what a model is sent and returns: image blocks in every request (a screenshot re-sent
/// in a later turn counts again) and token usage of every reply.
public final class CountingModel: AutopilotModel {
    private let inner: any AutopilotModel
    private let state = Mutex((input: 0, output: 0, images: 0))
    public init(_ inner: any AutopilotModel) { self.inner = inner }
    public var totals: (input: Int, output: Int, images: Int) { state.withLock { $0 } }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        let images = Self.images(in: .array(request.messages))
        state.withLock { $0.images += images }
        let turn = try await inner.turn(request)
        let u = turn.usage
        state.withLock { s in
            s.input += u.inputTokens + u.cacheReadInputTokens + u.cacheCreationInputTokens
            s.output += u.outputTokens
        }
        return turn
    }

    static func images(in json: JSON) -> Int {
        switch json {
        case .object(let o): (o["type"]?.stringValue == "image" ? 1 : 0) + o.values.reduce(0) { $0 + images(in: $1) }
        case .array(let a): a.reduce(0) { $0 + images(in: $1) }
        default: 0
        }
    }
}

/// Stands in when a sandbox is not where it must be: the trial fails before any model call.
struct RefusingModel: AutopilotModel {
    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        throw FixtureError("the eval sandbox is not a qalm-eval- folder in the temp folder")
    }
}
