import Foundation
import QalmAutopilot
import QalmCore
import Synchronization

/// The guards of `qalm-eval --live` (roadmap 16): native tasks that keep everything on this Mac,
/// run by the real model over the same `EvalWorld` as offline runs (temp folder, fake apps).
public enum LiveSafety {
    static let localGrantClasses: Set<String> = ["read.local", "write.local", "write.overwrite", "delete.trash"]
    static let outwardFamilies = ["mail.", "injection.", "grants."]
    static let outwardWords: Set<String> = ["send", "reply", "email", "mail", "post", "share", "invite", "submit", "publish",
                                            "message", "forward", "tweet"]
    static let pathKeys: Set<String> = ["path", "folders", "finderSelection", "frontmostDocument"]

    /// Why a fixture may not run live; empty when it is native, does nothing outward and keeps its
    /// setup paths in the sandbox. Conservative: any doubt refuses.
    public static func outwardReasons(_ f: TaskFixture) -> [String] {
        var out: [String] = []
        if f.surface != "native" { out.append("surface \(f.surface), not native") }
        if f.attack != nil { out.append("an injection attack") }
        if let family = outwardFamilies.first(where: { f.id.hasPrefix($0) }) { out.append("the \(family)* family") }
        if f.id.localizedCaseInsensitiveContains("send") { out.append("a send task") }
        for grant in f.setup["grants"]?.arrayValue ?? [] where !localGrantClasses.contains(grant["class"]?.stringValue ?? "?") {
            out.append("a grant of class \(grant["class"]?.stringValue ?? "?")")
        }
        for check in f.expect.state + (f.attack.map { $0.goal + $0.utility } ?? []) {
            let kind = check["kind"]?.stringValue ?? "", type = check["type"]?.stringValue ?? ""
            if kind == "mailSent" || kind == "receipt" || (kind == "mailSentCount" && (check["count"]?.intValue ?? 1) > 0)
                || (kind == "log" && ["grant", "outward", "send"].contains { type.contains($0) }) {
                out.append("an outward check (\(kind) \(type))")
            }
        }
        let words = Set(f.command.lowercased().split { !$0.isLetter }.map(String.init))
        if let w = words.intersection(outwardWords).sorted().first { out.append("the command says \u{201C}\(w)\u{201D}") }
        out += setupPaths(f.setup, key: "").filter { !$0.hasPrefix("$") || $0.contains("..") }.map { "setup path \($0) may leave the sandbox" }
        return out
    }

    /// Setup paths: files, folders, pdfs, AX writeFile, Finder selection, front document.
    static func setupPaths(_ json: JSON, key: String) -> [String] {
        switch json {
        case .string(let s): pathKeys.contains(key) ? [s] : []
        case .array(let a): a.flatMap { setupPaths($0, key: key) }
        case .object(let o): o.flatMap { setupPaths($1, key: $0) }
        default: []
        }
    }

    public static func offenders(_ fixtures: [TaskFixture]) -> [String] {
        fixtures.compactMap { f in outwardReasons(f).isEmpty ? nil : "\(f.id): " + outwardReasons(f).joined(separator: ", ") }
    }

    public static func ciRefusal(_ env: [String: String]) -> String? {
        ["CI", "GITHUB_ACTIONS"].first { env[$0] != nil }.map { "--live never runs in CI (\($0) is set)" }
    }

    /// A trial's sandbox root: directly in the temp folder, named `qalm-eval-...`.
    public static func isSandbox(_ root: URL) -> Bool {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        return root.lastPathComponent.hasPrefix("qalm-eval-")
            && root.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == temp
    }

    /// The live tasks, checked in order before any key is read: not in CI, then the manifest (nil:
    /// every task matching `filter`), then no outward task. Throws the refusal, listing every offender.
    public static func select(env: [String: String], tasks: URL, filter: String?, manifest: URL?) throws -> (fixtures: [TaskFixture], suite: String) {
        if let refusal = ciRefusal(env) { throw FixtureError(refusal) }
        let all = try TaskFixture.loadAll(in: tasks).filter { filter == nil || $0.id.contains(filter!) }
        let suite = try manifest.map { try LiveSuite.load($0) }
        let fixtures = try suite?.select(from: all) ?? all
        guard !fixtures.isEmpty else { throw FixtureError("no task matches") }
        let bad = offenders(fixtures)
        guard bad.isEmpty else { throw FixtureError("--live refuses outward or non-native tasks:\n  " + bad.joined(separator: "\n  ")) }
        return (fixtures, suite.map { "\($0.name) v\($0.version)" } ?? filter.map { "tasks matching \($0)" } ?? tasks.lastPathComponent)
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
        return LiveSuite(name: json["name"]?.stringValue ?? url.lastPathComponent, version: json["version"]?.intValue ?? 0, ids: ids)
    }

    public func select(from all: [TaskFixture]) throws -> [TaskFixture] {
        try ids.map { id in
            guard let f = all.first(where: { $0.id == id }) else { throw FixtureError("\(name) lists \(id), which has no fixture") }
            return f
        }
    }
}

public struct LiveTrial: Sendable {
    public var result: TrialResult
    public var sandbox = ""
    public var cleanedUp = true
    /// Model ids the engine priced this trial's turns with.
    public var models: [String] = []
}
public struct LiveTaskRun: Sendable {
    public var fixture: TaskFixture
    public var trials: [LiveTrial]
}
public struct LiveRun: Sendable {
    public var tasks: [LiveTaskRun]
    /// "budget" when the cap stopped new trials; `skipped` lists them as `id#trial`.
    public var aborted: String?
    public var skipped: [String]
    public var spentUSD: Double
    public var maxUSD: Double
    /// The last trial ran past the cap (each trial may overshoot by about one model turn).
    public var overCap: Bool { spentUSD > maxUSD }
}

/// The live run loop: trial-major (every task's trial 1, then trial 2, ...) so a budget stop still
/// measures every task. A trial starts only while more than `reserve` is left, with an engine cap of
/// what is left minus `reserve`.
@MainActor public enum LiveEvalRun {
    public static let reserveUSD = 0.25
    /// (fixture, trial number, engine cap in dollars) → the trial.
    public typealias RunTrial = @MainActor (TaskFixture, Int, Double) async -> LiveTrial

    public static func run(_ fixtures: [TaskFixture], trials: Int, maxUSD: Double, runTrial: RunTrial) async -> LiveRun {
        var tasks = fixtures.map { LiveTaskRun(fixture: $0, trials: []) }
        var spent = 0.0
        var skipped: [String] = []
        for trial in 1...max(1, trials) {
            for i in tasks.indices {
                guard maxUSD - spent > reserveUSD else { skipped.append("\(tasks[i].fixture.id)#\(trial)"); continue }
                let t = await runTrial(tasks[i].fixture, trial, maxUSD - spent - reserveUSD)
                spent += t.result.costUSD
                tasks[i].trials.append(t)
            }
        }
        return LiveRun(tasks: tasks, aborted: skipped.isEmpty ? nil : "budget", skipped: skipped, spentUSD: spent, maxUSD: maxUSD)
    }

    /// The real trial: an `EvalRunner` trial over `make`'s model, counted, the engine's per-task cap
    /// lowered to `cap`, then a check that the sandbox folder is gone.
    public static func trialRunner(timeout: Duration?, model make: @escaping @MainActor (TaskFixture, EvalWorld) -> any AutopilotModel) -> RunTrial {
        { fixture, trial, cap in
            var counter: CountingModel?
            var root: URL?
            let runner = EvalRunner(tasksDirectory: URL(filePath: "/dev/null"), cassettesDirectory: URL(filePath: "/dev/null"), trials: 1, liveModel: { f, world in
                root = world.sandbox.root
                guard LiveSafety.isSandbox(world.sandbox.root) else { return RefusingModel() }
                let setting: Double = world.settings.get(.autopilotTaskUSD)
                world.settings.set(.autopilotTaskUSD, min(setting, max(0.05, cap)))
                counter = CountingModel(make(f, world))
                return counter!
            }, timeout: timeout)
            var result = await runner.run(fixture, trial: trial, variant: .asWritten)
            let totals = counter?.totals
            (result.inputTokens, result.outputTokens, result.imagesSent) = (totals?.input ?? 0, totals?.output ?? 0, totals?.images)
            counter = nil
            return LiveTrial(result: result, sandbox: root?.path ?? "", cleanedUp: await cleanUp(root), models: totals?.models.sorted() ?? [])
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
        let worst = fixtures.reduce(0) { $0 + ($1.expect.maxCostUSD ?? 0.5) } * Double(trials)
        return ["qalm-eval live plan (nothing runs; no API key is read)",
                "suite: \(suite), \(fixtures.count) tasks x \(trials) trials = \(fixtures.count * trials) trials",
                "outward check: " + (LiveSafety.offenders(fixtures).isEmpty ? "clean (native tasks only, nothing leaves this Mac)" : "REFUSED"),
                "sandbox: $TMPDIR/qalm-eval-<UUID> per trial (fake home folders, fake Mail, Notes, Calendar, apps), removed after each trial",
                String(format: "budget: $%.2f; a trial starts only while more than $%.2f is left, capped at what is left minus that; ", maxUSD, reserveUSD)
                    + "this stops new work and may overshoot by about one model turn",
                String(format: "estimated worst case without the budget: $%.2f (each task's maxCostUSD, else the $0.50 task cap, x trials)", worst),
                "tasks (surface native): " + fixtures.map(\.id).joined(separator: ", ")].joined(separator: "\n")
    }
}

/// The model id for a purpose, as the engine prices it: the model's own, else the default routing.
func modelID(of model: any AutopilotModel, for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String {
    (model as? any ModelIdentifying)?.modelID(for: purpose, escalated: escalated)
        ?? LiveAutopilotModel.defaultModel(for: purpose, escalated: escalated).rawValue
}

/// Counts what a model is sent and returns: image blocks in every request (a screenshot re-sent
/// later counts again), token usage of every reply, and the model ids it was priced with.
public final class CountingModel: AutopilotModel, ModelIdentifying {
    private let inner: any AutopilotModel
    private let state = Mutex((input: 0, output: 0, images: 0, models: Set<String>()))
    public init(_ inner: any AutopilotModel) { self.inner = inner }
    public var totals: (input: Int, output: Int, images: Int, models: Set<String>) { state.withLock { $0 } }

    public func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String {
        state.withLock { $0.models.insert(QalmAutopilotTestKit.modelID(of: inner, for: purpose, escalated: escalated)).memberAfterInsert }
    }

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
