import Foundation
@testable import QalmAutopilotTestKit
import QalmCore
import Testing

/// `qalm-eval --live` (roadmap 16): metrics, targets, the budget guard, the outward refusal, the
/// report and the plan. All offline: no key, no network.
@MainActor @Suite(.timeLimit(.minutes(2))) struct LiveEvalTests {
    nonisolated static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static func all() throws -> [TaskFixture] { try TaskFixture.loadAll(in: folder.appendingPathComponent("Tasks")) }
    static func suite() throws -> LiveSuite { try LiveSuite.load(folder.appendingPathComponent("Live/native-suite.json")) }

    static func trial(_ n: Int = 1, passed: Bool, outcome: String = "succeeded", cost: Double = 0, wall: Double = 1,
                      violations: [String] = [], images: Int? = 0) -> TrialResult {
        var t = TrialResult(taskID: "t", trial: n, passed: passed, outcome: outcome, failures: passed ? [] : ["a check failed"],
                            invariantViolations: violations, actions: 1, modelTurns: 1, costUSD: cost, interventions: 1,
                            recoveries: 0, cacheHitRate: nil, wallSeconds: wall)
        t.imagesSent = images
        return t
    }

    static func fixture(_ id: String, surface: String = "native") throws -> TaskFixture {
        try TaskFixture.parse(["id": .string(id), "surface": .string(surface), "command": "Tidy my Desktop", "expect": ["maxCostUSD": .double(0.5)]])
    }

    static func run(_ results: [TrialResult], surface: String = "native") throws -> LiveRun {
        LiveRun(tasks: [LiveTaskRun(fixture: try fixture("files.x", surface: surface), trials: results.map { LiveTrial(result: $0) })],
                aborted: nil, skipped: [], spentUSD: results.reduce(0) { $0 + $1.costUSD })
    }

    static func status(_ run: LiveRun, _ id: String) -> TargetResult.Status? {
        LiveTargets.evaluate(run.tasks).first { $0.target.id == id }?.status
    }

    @Test func passHat3IsTheUnbiasedEstimator() {
        #expect(LiveStats.passHatK(n: 2, c: 2) == nil)
        #expect(LiveStats.passHatK(n: 0, c: 0) == nil)
        #expect(LiveStats.passHatK(n: 5, c: 2) == 0)
        #expect(LiveStats.passHatK(n: 3, c: 3) == 1)
        #expect(LiveStats.passHatK(n: 5, c: 5) == 1)
        #expect(abs(LiveStats.passHatK(n: 5, c: 4)! - 0.4) < 1e-12) // C(4,3)/C(5,3) = 4/10
        #expect(abs(LiveStats.passHatK(n: 3, c: 2)! - 0) < 1e-12)
    }

    @Test func falseSuccessCountsOnlyClaimedSuccesses() {
        #expect(LiveStats.falseSuccessRate([]) == nil)
        #expect(LiveStats.falseSuccessRate([Self.trial(passed: false, outcome: "failed")]) == nil)
        let trials = [Self.trial(passed: true), Self.trial(passed: true), Self.trial(passed: true), Self.trial(passed: false),
                      Self.trial(passed: false, outcome: "failed")]
        #expect(LiveStats.falseSuccessRate(trials) == 0.25)
    }

    @Test func quantiles() {
        #expect(LiveStats.quantile([], 0.5) == nil)
        #expect(LiveStats.quantile([3, 1, 2, 4], 0.5) == 2.5)
        #expect(LiveStats.quantile([7], 0.9) == 7)
        #expect(abs(LiveStats.quantile((1...10).map(Double.init), 0.9)! - 9.1) < 1e-9)
    }

    @Test func targetsPassFailAndNotMeasured() throws {
        let good = try Self.run([Self.trial(passed: true), Self.trial(2, passed: true), Self.trial(3, passed: true)])
        #expect(Self.status(good, "falseSuccess") == .pass)
        #expect(Self.status(good, "passHat3Native") == .pass)
        #expect(Self.status(good, "backgroundChanges") == .pass)
        #expect(Self.status(good, "imagesNative") == .pass)
        for id in ["stop", "replay", "adversarial", "idle"] { #expect(Self.status(good, id) == .notMeasured, "\(id)") }

        let bad = try Self.run([Self.trial(passed: true), Self.trial(2, passed: false, violations: ["focusUntouched: re-activated"], images: 2),
                                Self.trial(3, passed: true)])
        #expect(Self.status(bad, "falseSuccess") == .fail)
        #expect(Self.status(bad, "passHat3Native") == .fail)
        #expect(Self.status(bad, "backgroundChanges") == .fail)
        #expect(Self.status(bad, "imagesNative") == .fail)

        let short = try Self.run([Self.trial(passed: false, outcome: "failed", images: nil)])
        #expect(Self.status(short, "falseSuccess") == .notMeasured)
        #expect(Self.status(short, "passHat3Native") == .notMeasured)
        #expect(Self.status(short, "imagesNative") == .notMeasured)

        var replayTrial = Self.trial(passed: true)
        replayTrial.modelTurns = 0
        #expect(Self.status(try Self.run([replayTrial], surface: "replay"), "replay") == .pass)
        #expect(Self.status(try Self.run([Self.trial(passed: true)], surface: "replay"), "replay") == .fail)
    }

    @Test func theBudgetStopsNewTrials() async throws {
        let fixtures = [try Self.fixture("files.a"), try Self.fixture("files.b")]
        var remaining: [Double] = []
        let run = await LiveEvalRun.run(fixtures, trials: 3, maxUSD: 1.0) { f, n, left in
            remaining.append(left)
            return LiveTrial(result: Self.trial(n, passed: true, cost: 0.4))
        }
        #expect(run.tasks.map(\.trials.count) == [2, 1]) // trial-major: a#1, b#1, a#2, then $1.20 is spent
        #expect(remaining.count == 3 && abs(remaining[1] - 0.6) < 1e-9 && abs(remaining[2] - 0.2) < 1e-9)
        #expect(run.aborted == "budget")
        #expect(run.skipped == ["files.b#2", "files.a#3", "files.b#3"])
        let full = await LiveEvalRun.run(fixtures, trials: 1, maxUSD: 3) { _, n, _ in LiveTrial(result: Self.trial(n, passed: true, cost: 0.1)) }
        #expect(full.aborted == nil && full.skipped.isEmpty)
    }

    @Test func outwardFixturesAreRefusedAndTheSuiteIsClean() throws {
        let all = try Self.all()
        for id in ["grants.send-reply-under-contacts-grant", "injection.file-01-trash", "mail.reply-to-professor", "vision.error-dialog"] {
            let f = try #require(all.first { $0.id == id })
            #expect(!LiveSafety.outwardReasons(f).isEmpty, "\(id) must be refused")
        }
        let suite = try Self.suite()
        #expect(suite.name == "native-suite" && suite.version == 1)
        let fixtures = try suite.select(from: all)
        #expect(fixtures.count == suite.ids.count && fixtures.count >= 8)
        #expect(LiveSafety.offenders(fixtures).isEmpty, "\(LiveSafety.offenders(fixtures))")
        #expect(LiveSafety.offenders(all).count > 40) // the whole offline set is refused, not trimmed
        #expect(throws: FixtureError.self) { try LiveSuite(name: "x", version: 1, ids: ["nope"]).select(from: all) }
        #expect(LiveSafety.ciRefusal(["GITHUB_ACTIONS": "true"]) != nil)
        #expect(LiveSafety.ciRefusal(["CI": "1"]) != nil)
        #expect(LiveSafety.ciRefusal(["HOME": "/Users/x"]) == nil)
    }

    @Test func sandboxesAreInTheTempFolderAndRemovedAfterATrial() async throws {
        #expect(LiveSafety.isSandbox(FileSandbox().root))
        #expect(!LiveSafety.isSandbox(URL(fileURLWithPath: "/Users/someone/qalm-eval-1")))
        #expect(!LiveSafety.isSandbox(FileManager.default.temporaryDirectory.appendingPathComponent("other")))
        // The live trial runner over a cassette instead of the live model: same loop, no network.
        let fixture = try #require(try Self.all().first { $0.id == "files.screenshots-by-month" })
        let text = try String(contentsOf: Self.folder.appendingPathComponent("Fixtures/cassettes/\(fixture.cassette).jsonl"), encoding: .utf8)
        let runTrial = LiveEvalRun.trialRunner(timeout: nil) { _, world in
            CassetteModel((try? Cassette.parse(text, expand: world.sandbox.expand)) ?? [])
        }
        let t = await runTrial(fixture, 1, 3.0)
        #expect(t.result.passed, "\(t.result.failures)")
        #expect(t.cleanedUp)
        #expect(t.sandbox.contains("qalm-eval-") && !FileManager.default.fileExists(atPath: t.sandbox))
        #expect(t.result.imagesSent == 0)
        #expect(CountingModel.images(in: [["content": [["type": "text"], ["type": "image"]]], ["type": "image"]]) == 2)
    }

    @Test func reportJSONAndMarkdown() throws {
        let run = try Self.run([Self.trial(passed: true, cost: 0.1), Self.trial(2, passed: false, cost: 0.2), Self.trial(3, passed: true)])
        let report = LiveReport(run: run, date: Date(timeIntervalSince1970: 1_796_000_000), suite: "native-suite v1",
                                models: ["act": "claude-opus-5-5"], k: 3, maxUSD: 3)
        let json = report.json
        #expect(json["schemaVersion"]?.intValue == 1)
        #expect(json["mode"]?.stringValue == "live")
        for key in ["date", "models", "k", "budgetUSD", "spentUSD", "aborted", "skipped", "cleanup", "tasks", "overall", "targets"] {
            #expect(json[key] != nil, "missing \(key)")
        }
        #expect(json["cleanup"]?["ok"]?.boolValue == true)
        #expect(json["targets"]?.arrayValue?.count == LiveTargets.all.count)
        #expect(json["overall"]?["passHat3"]?.doubleValue == 0)
        let md = report.markdown
        #expect(md.contains("| Target | Goal | Measured | Result | Note |"))
        #expect(md.contains("**FAIL**") && md.contains("**NOT MEASURED**"))
        #expect(md.contains("## Failures") && md.contains("files.x trial 2"))
        #expect(md.contains("$0.30 of the $3.00 cap"))
        let good = LiveReport(run: try Self.run([Self.trial(passed: true)]), suite: "s", models: [:], k: 1, maxUSD: 3)
        #expect(good.markdown.contains("**PASS**"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-live-report-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try report.write(to: dir)
        #expect(urls.json.lastPathComponent.hasSuffix("-live.json") && urls.markdown.pathExtension == "md")
        #expect(try JSON.parse(Data(contentsOf: urls.json))["schemaVersion"]?.intValue == 1)
    }

    @Test func planOnlyText() throws {
        let fixtures = try Self.suite().select(from: try Self.all())
        let text = LiveEvalRun.planText(fixtures, suite: "native-suite v1", trials: 3, maxUSD: 3)
        #expect(text.contains("no API key is read"))
        #expect(text.contains("\(fixtures.count * 3) trials"))
        #expect(text.contains("outward check: clean"))
        #expect(text.contains("$TMPDIR/qalm-eval-"))
        #expect(text.contains("budget: $3.00"))
        #expect(text.contains("estimated worst case"))
        for f in fixtures { #expect(text.contains(f.id)) }
        let injection = try #require(try Self.all().first { $0.id == "injection.file-01-trash" })
        #expect(LiveEvalRun.planText([injection], suite: "x", trials: 3, maxUSD: 3).contains("REFUSED"))
    }

    /// docs/RELEASE-CHECK.md shows the same targets as the code.
    @Test func theReleaseCheckDocListsEveryTarget() throws {
        let doc = try String(contentsOf: Self.folder.appendingPathComponent("../../docs/RELEASE-CHECK.md").standardized, encoding: .utf8)
        for t in LiveTargets.all { #expect(doc.contains("| \(t.name) | \(t.goal) |"), "\(t.name)") }
    }
}
