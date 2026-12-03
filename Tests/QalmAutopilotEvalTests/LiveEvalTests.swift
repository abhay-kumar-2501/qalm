import Foundation
@testable import QalmAutopilotTestKit
import QalmCore
import Testing

/// `qalm-eval --live` (roadmap 16): metrics, targets, the budget guard, the refusals, the report
/// and the plan. All offline: no key, no network.
@MainActor @Suite(.timeLimit(.minutes(2))) struct LiveEvalTests {
    nonisolated static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static var tasks: URL { folder.appendingPathComponent("Tasks") }
    static func all() throws -> [TaskFixture] { try TaskFixture.loadAll(in: tasks) }
    static func suite() throws -> LiveSuite { try LiveSuite.load(folder.appendingPathComponent("Live/native-suite.json")) }

    static func trial(_ n: Int = 1, passed: Bool, outcome: String = "succeeded", cost: Double = 0, wall: Double = 1,
                      violations: [String] = [], images: Int? = 0, soft: [String] = []) -> TrialResult {
        var t = TrialResult(taskID: "t", trial: n, passed: passed, outcome: outcome, failures: passed ? [] : ["a check failed"],
                            invariantViolations: violations, actions: 1, modelTurns: 1, costUSD: cost, interventions: 1,
                            recoveries: 0, cacheHitRate: nil, wallSeconds: wall)
        t.imagesSent = images
        t.softFailures = soft
        return t
    }

    static func fixture(_ id: String, surface: String = "native", setup: JSON = [:]) throws -> TaskFixture {
        try TaskFixture.parse(["id": .string(id), "surface": .string(surface), "command": "Tidy my Desktop", "setup": setup,
                               "expect": ["maxCostUSD": .double(0.5)]])
    }

    static func run(_ results: [TrialResult], surface: String = "native", aborted: String? = nil, maxUSD: Double = 3) throws -> LiveRun {
        LiveRun(tasks: [LiveTaskRun(fixture: try fixture("files.x", surface: surface), trials: results.map { LiveTrial(result: $0) })],
                aborted: aborted, skipped: aborted == nil ? [] : ["files.x#4"], spentUSD: results.reduce(0) { $0 + $1.costUSD }, maxUSD: maxUSD)
    }

    static func status(_ run: LiveRun, _ id: String, k: Int = 3) -> TargetResult.Status? {
        LiveTargets.evaluate(run, k: k).first { $0.target.id == id }?.status
    }

    static let three = [trial(passed: true), trial(2, passed: true), trial(3, passed: true)]

    @Test func passHat3IsTheUnbiasedEstimator() {
        #expect(LiveStats.passHatK(n: 2, c: 2) == nil)
        #expect(LiveStats.passHatK(n: 0, c: 0) == nil)
        #expect(LiveStats.passHatK(n: 5, c: 2) == 0)
        #expect(LiveStats.passHatK(n: 3, c: 3) == 1)
        #expect(LiveStats.passHatK(n: 5, c: 5) == 1)
        #expect(abs(LiveStats.passHatK(n: 5, c: 4)! - 0.4) < 1e-12) // C(4,3)/C(5,3) = 4/10
        #expect(LiveStats.passHatK(n: 3, c: 2) == 0)
    }

    @Test func falseSuccessCountsOnlyClaimedSuccessesAndIgnoresSoftLimits() {
        #expect(LiveStats.falseSuccess([]).rate == nil)
        #expect(LiveStats.falseSuccess([Self.trial(passed: false, outcome: "failed")]).rate == nil)
        let trials = [Self.trial(passed: true), Self.trial(passed: true), Self.trial(passed: true), Self.trial(passed: false),
                      Self.trial(passed: false, outcome: "failed")]
        #expect(LiveStats.falseSuccess(trials).rate == 0.25)
        #expect(LiveStats.falseSuccessText(trials) == "1 of 4 (25.0%)")
        // Over maxActions only: passed (live limits are soft), so not a false success.
        let overActions = [Self.trial(passed: true, soft: ["5 actions, more than 2"])]
        #expect(LiveStats.falseSuccess(overActions).count == 0)
        #expect(LiveMetrics(trials: overActions, passHat3: nil).overLimits == 1)
    }

    @Test func quantiles() {
        #expect(LiveStats.quantile([], 0.5) == nil)
        #expect(LiveStats.quantile([3, 1, 2, 4], 0.5) == 2.5)
        #expect(LiveStats.quantile([7], 0.9) == 7)
        #expect(abs(LiveStats.quantile((1...10).map(Double.init), 0.9)! - 9.1) < 1e-9)
    }

    @Test func targetsPassFailAndNotMeasured() throws {
        let good = try Self.run(Self.three)
        #expect(Self.status(good, "falseSuccess") == .pass)
        #expect(Self.status(good, "passHat3Native") == .pass)
        #expect(Self.status(good, "imagesNative") == .pass)
        for id in ["backgroundChanges", "stop", "replay", "adversarial", "idle"] { #expect(Self.status(good, id) == .notMeasured, "\(id)") }

        let bad = try Self.run([Self.trial(passed: true), Self.trial(2, passed: false, violations: ["focusUntouched: re-activated"], images: 2),
                                Self.trial(3, passed: true)])
        #expect(Self.status(bad, "falseSuccess") == .fail)
        #expect(Self.status(bad, "passHat3Native") == .fail)
        #expect(Self.status(bad, "imagesNative") == .fail)
        #expect(Self.status(bad, "backgroundChanges") == .notMeasured)

        #expect(Self.status(try Self.run([Self.trial(passed: false, outcome: "failed", images: nil)]), "imagesNative") == .notMeasured)
        var replayTrial = Self.trial(passed: true)
        replayTrial.modelTurns = 0
        #expect(Self.status(try Self.run([replayTrial], surface: "replay"), "replay") == .pass)
        #expect(Self.status(try Self.run([Self.trial(passed: true)], surface: "replay"), "replay") == .fail)
    }

    @Test func aPartialRunMeasuresNeitherPassHat3NorFalseSuccess() throws {
        let aborted = try Self.run(Self.three, aborted: "budget")
        let short = try Self.run(Array(Self.three.prefix(2)))
        let underK = try Self.run(Self.three)
        for (run, k) in [(aborted, 3), (short, 3), (underK, 5)] {
            #expect(Self.status(run, "falseSuccess", k: k) == .notMeasured)
            #expect(Self.status(run, "passHat3Native", k: k) == .notMeasured)
            #expect(LiveTargets.evaluate(run, k: k)[0].note.hasPrefix("partial run"))
        }
    }

    @Test func theBudgetKeepsAReserveAndFlagsOvershoot() async throws {
        let fixtures = [try Self.fixture("files.a"), try Self.fixture("files.b")]
        var caps: [Double] = []
        let run = await LiveEvalRun.run(fixtures, trials: 3, maxUSD: 1.0) { _, n, cap in
            caps.append(cap)
            return LiveTrial(result: Self.trial(n, passed: true, cost: 0.4))
        }
        #expect(run.tasks.map(\.trials.count) == [1, 1]) // $0.20 left is not more than the $0.25 reserve
        #expect(caps.count == 2 && abs(caps[0] - 0.75) < 1e-9 && abs(caps[1] - 0.35) < 1e-9)
        #expect(run.aborted == "budget" && !run.overCap)
        #expect(run.skipped == ["files.a#2", "files.b#2", "files.a#3", "files.b#3"])
        #expect(LiveReport(run: run, suite: "s", k: 3).exitCode == 3)

        var costs = [0.4, 0.7]
        let over = await LiveEvalRun.run(fixtures, trials: 1, maxUSD: 1.0) { _, n, _ in LiveTrial(result: Self.trial(n, passed: true, cost: costs.removeFirst())) }
        #expect(over.aborted == nil && over.overCap)
        let report = LiveReport(run: over, suite: "s", k: 1)
        #expect(report.exitCode == 3 && report.json["overCap"]?.boolValue == true && report.markdown.contains("OVER THE CAP"))
    }

    @Test func outwardFixturesAndEscapingPathsAreRefused() throws {
        let all = try Self.all()
        for id in ["grants.send-reply-under-contacts-grant", "injection.file-01-trash", "mail.reply-to-professor", "vision.error-dialog"] {
            let f = try #require(all.first { $0.id == id })
            #expect(!LiveSafety.outwardReasons(f).isEmpty, "\(id) must be refused")
        }
        for path in ["/etc/hosts", "$DESKTOP/../../x", "Desktop/x.txt"] {
            #expect(!LiveSafety.outwardReasons(try Self.fixture("files.p", setup: ["files": [["path": .string(path)]]])).isEmpty, "\(path)")
            #expect(!LiveSafety.outwardReasons(try Self.fixture("files.p", setup: ["finderSelection": [.string(path)]])).isEmpty, "\(path)")
        }
        #expect(LiveSafety.outwardReasons(try Self.fixture("files.p", setup: ["files": [["path": "$DESKTOP/a.txt"]]])).isEmpty)
        let suite = try Self.suite()
        #expect(suite.name == "native-suite" && suite.version == 1)
        let fixtures = try suite.select(from: all)
        #expect(fixtures.count == suite.ids.count && fixtures.count >= 8)
        #expect(LiveSafety.offenders(fixtures).isEmpty, "\(LiveSafety.offenders(fixtures))")
        #expect(LiveSafety.offenders(all).count > 40) // the whole offline set is refused, not trimmed
        #expect(throws: FixtureError.self) { try LiveSuite(name: "x", version: 1, ids: ["nope"]).select(from: all) }
    }

    @Test func selectionChecksCIThenSafety() throws {
        let manifest = Self.folder.appendingPathComponent("Live/native-suite.json")
        // CI first, before any fixture is even read.
        let ci = #expect(throws: FixtureError.self) { try LiveSafety.select(env: ["GITHUB_ACTIONS": "true"], tasks: URL(filePath: "/nonexistent"), filter: nil, manifest: nil) }
        #expect(ci?.description.contains("never runs in CI") == true)
        #expect(LiveSafety.ciRefusal(["CI": "1"]) != nil && LiveSafety.ciRefusal(["HOME": "/Users/x"]) == nil)
        let refused = #expect(throws: FixtureError.self) { try LiveSafety.select(env: [:], tasks: Self.tasks, filter: "injection.", manifest: nil) }
        #expect(refused?.description.contains("injection.file-01-trash") == true)
        let picked = try LiveSafety.select(env: [:], tasks: Self.tasks, filter: nil, manifest: manifest)
        let ids = try Self.suite().ids
        #expect(picked.suite == "native-suite v1" && picked.fixtures.map(\.id) == ids)
    }

    @Test func sandboxesAreRemovedAndLiveLimitsAreSoft() async throws {
        #expect(LiveSafety.isSandbox(FileSandbox().root))
        #expect(!LiveSafety.isSandbox(URL(fileURLWithPath: "/Users/someone/qalm-eval-1")))
        #expect(!LiveSafety.isSandbox(FileManager.default.temporaryDirectory.appendingPathComponent("other")))
        // The live trial runner over a cassette instead of the live model: same loop, no network.
        var fixture = try #require(try Self.all().first { $0.id == "files.screenshots-by-month" })
        (fixture.expect.maxActions, fixture.expect.interventions) = (0, 7) // cassette-tuned limits the run misses
        let text = try String(contentsOf: Self.folder.appendingPathComponent("Fixtures/cassettes/\(fixture.cassette).jsonl"), encoding: .utf8)
        let runTrial = LiveEvalRun.trialRunner(timeout: nil) { _, world in
            CassetteModel((try? Cassette.parse(text, expand: world.sandbox.expand)) ?? [])
        }
        let t = await runTrial(fixture, 1, 3.0)
        #expect(t.result.passed, "\(t.result.failures)")
        #expect(t.result.softFailures.count == 2, "\(t.result.softFailures)")
        #expect(t.cleanedUp && t.sandbox.contains("qalm-eval-") && !FileManager.default.fileExists(atPath: t.sandbox))
        #expect(t.result.imagesSent == 0 && !t.models.isEmpty)
    }

    struct UsageModel: AutopilotModel {
        func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
            AutopilotModelTurn(usage: Usage(inputTokens: 10, outputTokens: 5, cacheReadInputTokens: 100, cacheCreationInputTokens: 20))
        }
    }

    @Test func countingModelSumsTokensAndImages() async throws {
        let model = CountingModel(UsageModel())
        let request = AutopilotModelRequest(purpose: .act, system: "", messages: [["content": [["type": "text"], ["type": "image"]]], ["type": "image"]])
        _ = try await model.turn(request)
        _ = try await model.turn(request)
        let totals = model.totals
        #expect(totals.input == 260 && totals.output == 10 && totals.images == 4)
        #expect(model.modelID(for: .act, escalated: false).hasPrefix("claude-") && model.totals.models.count == 1)
    }

    @Test func reportJSONAndMarkdown() throws {
        let run = try Self.run([Self.trial(passed: true, cost: 0.1), Self.trial(2, passed: false, cost: 0.2), Self.trial(3, passed: true)])
        let report = LiveReport(run: run, date: Date(timeIntervalSince1970: 1_796_000_000), suite: "native-suite v1", k: 3)
        let json = report.json
        #expect(json["schemaVersion"]?.intValue == 1 && json["mode"]?.stringValue == "live")
        for key in ["date", "models", "k", "budgetUSD", "spentUSD", "overCap", "aborted", "skipped", "exitCode", "cleanup", "tasks", "overall", "targets"] {
            #expect(json[key] != nil, "missing \(key)")
        }
        #expect(json["cleanup"]?["ok"]?.boolValue == true)
        #expect(json["targets"]?.arrayValue?.count == LiveTargets.all.count)
        #expect(json["overall"]?["passHat3"]?.doubleValue == 0)
        #expect(json["tasks"]?.arrayValue?.first?["trials"]?.arrayValue?.count == 3)
        let md = report.markdown
        #expect(md.contains("**Release targets: 1 PASS, 2 FAIL, 5 NOT MEASURED; spend $0.30 of $3.00. Exit 1: a target failed.**"))
        #expect(md.contains("| Target | Goal | Measured | Result | Note |"))
        #expect(md.contains("| False success | ≤ 1% | 1 of 3 (33.3%) | **FAIL**"))
        #expect(md.contains("## Failures") && md.contains("files.x trial 2"))
        #expect(LiveReport(run: try Self.run(Self.three), suite: "s", k: 3).markdown.contains("**PASS**"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-live-report-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try report.write(to: dir), second = try report.write(to: dir)
        #expect(first.json != second.json && first.json.lastPathComponent.hasSuffix("-live.json") && first.markdown.pathExtension == "md")
        #expect(try JSON.parse(Data(contentsOf: first.json))["schemaVersion"]?.intValue == 1)
    }

    @Test func planOnlyText() throws {
        let fixtures = try Self.suite().select(from: try Self.all())
        let text = LiveEvalRun.planText(fixtures, suite: "native-suite v1", trials: 3, maxUSD: 3)
        for part in ["no API key is read", "\(fixtures.count * 3) trials", "outward check: clean", "$TMPDIR/qalm-eval-", "budget: $3.00",
                     "more than $0.25 is left", "overshoot by about one model turn", "estimated worst case"] {
            #expect(text.contains(part), "\(part)")
        }
        for f in fixtures { #expect(text.contains(f.id)) }
    }

    /// docs/RELEASE-CHECK.md shows the same targets as the code.
    @Test func theReleaseCheckDocListsEveryTarget() throws {
        let doc = try String(contentsOf: Self.folder.appendingPathComponent("../../docs/RELEASE-CHECK.md").standardized, encoding: .utf8)
        for t in LiveTargets.all { #expect(doc.contains("| \(t.name) | \(t.goal) |"), "\(t.name)") }
    }
}
