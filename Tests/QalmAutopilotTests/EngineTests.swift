import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// The loop and states (10A.4) against the scripted model.
@MainActor @Suite(.timeLimit(.minutes(5))) struct EngineLoopTests {
    @Test func planApproveActFinish() async throws {
        let list = FakeTool("files_list", output: { _ in AutopilotToolOutput(content: "a.png, b.png", untrusted: true, source: "folder: Desktop") })
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_list"), Turns.finish("Listed 2 files.")]), tools: [list])
        let id = h.engine.submit(instruction: "list my desktop")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        #expect(h.snapshot(id)?.plan?.steps.count == 1)
        #expect(list.runs == 0)
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(list.runs == 1)
        #expect(h.snapshot(id)?.summary == "Listed 2 files.")
        #expect(h.snapshot(id)?.toolRounds == 1)

        // The planner: one structured-output request, no tools, the user's words.
        let planRequest = h.model.actRequests[0]
        #expect(planRequest.purpose == .plan && planRequest.tools.isEmpty)
        #expect(planRequest.outputSchema == PlannerPrompt.schema)
        #expect(planRequest.messages.first?["content"]?.stringValue?.contains("list my desktop") == true)

        // The step's tool list is fixed and ordered: its profile's tools, then the control tools.
        let names = h.model.actRequests[1].tools.compactMap { $0["name"]?.stringValue }
        #expect(names == ["files_list", "step_done", "ask_user", "request_replan", "finish", "handoff"])
        #expect(Set(h.model.stepRequests.map(\.tools)).count == 1)

        // Untrusted output reaches the model wrapped and marked.
        let result = try #require(toolResults(h.model.actRequests[2]).first)
        let wrapped = try JSON.parse(resultText(result))
        #expect(wrapped["untrusted"] == true)
        #expect(wrapped["source"]?.stringValue == "folder: Desktop")

        // History is append-only and assistant content is resent exactly as received.
        let second = h.model.actRequests[1].messages
        #expect(h.model.actRequests[2].messages.prefix(second.count) == second[...])

        let types = h.logTypes(id)
        for t in ["instruction", "plan_turn", "plan", "plan_approved", "step_start", "model_turn", "tool_call", "tool_result",
                  "step_done", "step_verified", "goal_check", "finished"] {
            #expect(types.contains(t), "log lacks \(t)")
        }
    }

    /// The app the task was typed in front of reaches every tool call (`frontmost_document`).
    @Test func theOriginAppReachesTheTools() async {
        final class Probe: AutopilotTool, @unchecked Sendable {
            let name = "frontmost_document"
            let description = "probe"
            let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
            let tier = AutopilotTier.directAPI
            let effect = ToolEffect.read
            var seen: [AutopilotTaskOrigin?] = []
            func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
                seen.append(scope.originApp)
                return AutopilotToolOutput(content: "ok")
            }
        }
        let probe = Probe()
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("frontmost_document"), Turns.finish()]), tools: [probe])
        let origin = AutopilotTaskOrigin(pid: 77, bundleID: "com.apple.Preview")
        let id = h.engine.submit(instruction: "summarise this document", originApp: origin)
        await h.until("plan card") { h.state(id) == .awaitingStart }
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(probe.seen == [origin])
        #expect(h.log(id).first?["origin_app"]?.stringValue == "com.apple.Preview")
    }

    /// `verb_run` reads the verb registry (main actor) from `effect(for:)`, `describe(input:)` and
    /// `previewLines(input:)`: the engine must call all three on the main thread.
    @Test func classificationHooksRunOnTheMainThread() async {
        final class Probe: AutopilotTool, @unchecked Sendable {
            let name = "verb_run"
            let description = "probe"
            let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
            let tier = AutopilotTier.directAPI
            let effect = ToolEffect.localReversible
            var onMain: [Bool] = []
            func effect(for input: JSON) -> ToolEffect { onMain.append(Thread.isMainThread); return .outward }
            func describe(input: JSON) -> String { onMain.append(Thread.isMainThread); return "probe" }
            func previewLines(input: JSON) -> [String] { onMain.append(Thread.isMainThread); return ["probe"] }
            func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput { AutopilotToolOutput(content: "ok") }
        }
        let probe = Probe()
        let h = Harness(model: TestModel([Turns.plan(effects: [.outward], toolsets: ["system"]), Turns.call("verb_run"), Turns.finish()]),
                        tools: [probe])
        let id = await h.startApproved()
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(probe.onMain.count >= 3 && probe.onMain.allSatisfy { $0 })
        h.engine.stop(id)
    }

    /// The planner reads no untrusted content and has no tools; nothing acts before approval.
    @Test func noActingToolBeforeTheApprovedPlan() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_list"), Turns.finish()]), tools: [list])
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        #expect(list.runs == 0)
        #expect(h.model.actRequests.count == 1 && h.model.actRequests[0].purpose == .plan)
        #expect(h.model.actRequests[0].tools.isEmpty)
        h.engine.stop(id)
        #expect(list.runs == 0)
    }

    @Test func revisingThePlanReplans() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.plan(apps: [nil, nil]), Turns.finish()]))
        let id = h.engine.submit(instruction: "move screenshots")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        h.engine.revisePlan(id, instruction: "move screenshots, but only PNGs")
        await h.until("second plan card") { h.state(id) == .awaitingStart && h.snapshot(id)?.plan?.steps.count == 2 }
        #expect(h.snapshot(id)?.instruction == "move screenshots, but only PNGs")
        #expect(h.model.planRequests[1].messages.first?["content"]?.stringValue?.contains("only PNGs") == true)
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
    }

    @Test func tierTwoForAnAppWithDirectToolsIsSentBackOnce() async {
        let notes = FakeTool("notes_create", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(apps: ["com.apple.Notes"], tiers: [2]),
                                          Turns.plan(apps: ["com.apple.Notes"], tiers: [1])]), tools: [notes])
        let id = h.engine.submit(instruction: "make a note")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        #expect(h.model.actRequests[1].messages.last?["content"]?.stringValue?.contains("Re-plan it on the native surface") == true)
        #expect(h.model.actRequests[1].messages.count == 3)   // the same planning conversation
        #expect(h.snapshot(id)?.plan?.steps.first?.tier == .directAPI)
        h.engine.stop(id)
    }

    @Test func tooManyStepsAreRejected() async {
        let h = Harness(model: TestModel([Turns.plan(apps: Array(repeating: nil, count: 13)), Turns.plan()]))
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        #expect(h.model.actRequests[1].messages.last?["content"]?.stringValue?.contains("at most 12") == true)
        h.engine.stop(id)
    }

    @Test func refusalRunsNothingFromThatTurn() async {
        let list = FakeTool("files_list")
        var refusal = ScriptedAutopilotModel.toolTurn("files_list", [:])
        refusal.stopReason = "refusal"
        let h = Harness(model: TestModel([Turns.plan(), .turn(refusal)]), tools: [list])
        let id = await h.startApproved()
        await h.until("failed") { h.state(id) == .done(.failed) }
        #expect(list.runs == 0)
    }

    @Test func apiFailureEndsTheTaskVisibly() async {
        let h = Harness(model: TestModel([.fail(.api(.missingKey))]))
        let id = h.engine.submit(instruction: "x")
        await h.until("failed") { h.state(id) == .done(.failed) }
        #expect(h.snapshot(id)?.summary == ClaudeError.missingKey.userMessage)
    }

    @Test func askUserWaitsAndPassesTheAnswerOn() async {
        let ask = Turns.call("ask_user", ["question": "Which Friday?", "choices": ["Dec 4", "Dec 11"]])
        let h = Harness(model: TestModel([Turns.plan(), ask, Turns.finish()]))
        let id = await h.startApproved()
        await h.until("question") { h.state(id) == .awaitingUser(.question) }
        #expect(h.snapshot(id)?.pending?.choices == ["Dec 4", "Dec 11"])
        h.engine.answer(.choice("Dec 11"), for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(resultText(toolResults(h.model.actRequests[2])[0]) == "The user answered: Dec 11")
    }

    @Test func oneTaskAtATimeOthersQueue() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.finish("first"), Turns.plan(), Turns.finish("second")]))
        let first = h.engine.submit(instruction: "first")
        let second = h.engine.submit(instruction: "second")
        await h.until("first plan") { h.state(first) == .awaitingStart }
        #expect(h.state(second) == .queued)
        h.engine.approvePlan(first)
        await h.until("second plan") { h.state(second) == .awaitingStart }
        #expect(h.state(first) == .done(.succeeded))
        h.engine.approvePlan(second)
        await h.until("second done") { h.state(second) == .done(.succeeded) }
        #expect(h.engine.tasks.map(\.id) == [second, first])
    }

    @Test func idleEngineHoldsNoObserver() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.finish()]))
        #expect(!h.lifecycle.isInstalled)
        let id = h.engine.submit(instruction: "x")
        await h.until("plan") { h.state(id) == .awaitingStart }
        #expect(h.lifecycle.isInstalled)
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id)?.isFinished == true }
        #expect(!h.lifecycle.isInstalled)
    }

    @Test func screenLockPauses() async {
        let gate = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_list"), Turns.finish()]), tools: [gate])
        let id = h.engine.submit(instruction: "x")
        await h.until("plan") { h.state(id) == .awaitingStart }
        h.lifecycle.fire?()
        h.engine.approvePlan(id)
        await h.until("paused") { h.state(id) == .paused }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(gate.runs == 0)
        h.engine.resume(id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(gate.runs == 1)
    }

    @Test func withoutScreenRecordingTierThreeIsAbsent() async {
        let h = Harness(model: TestModel([Turns.plan(tiers: [3]), Turns.plan(tiers: [2]), Turns.finish()]), screenRecording: false)
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        #expect(h.model.actRequests[0].messages[0]["content"]?.stringValue?.contains("vision: not available") == true)
        #expect(h.model.actRequests[1].messages.last?["content"]?.stringValue?.contains("not available") == true)
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id)?.isFinished == true }
        let names = h.model.stepRequests[0].tools.compactMap { $0["name"]?.stringValue }
        #expect(!names.contains("window_screenshot"))
        #expect(!names.contains("ax_press_at"))
        #expect(names.contains("ax_snapshot"))
    }
}

/// Stop (10A.4, 10A.7 item 3): `stopped` within 500 ms, no tool call afterwards.
@MainActor @Suite(.timeLimit(.minutes(5))) struct StopTests {
    func measureStop(_ h: Harness, _ id: TaskID) -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        h.engine.stop(id)
        #expect(h.state(id) == .done(.stopped))
        return clock.now - start
    }

    @Test func stopDuringANetworkStream() async {
        for _ in 0..<20 {
            let list = FakeTool("files_list")
            let h = Harness(model: TestModel([Turns.plan(), .hang, Turns.call("files_list")]), tools: [list])
            let id = await h.startApproved()
            await h.until("streaming") { h.model.actRequests.count == 2 }
            #expect(measureStop(h, id) < .milliseconds(500))
            try? await Task.sleep(for: .milliseconds(20))
            #expect(list.runs == 0)
            #expect(h.model.actRequests.count == 2)
        }
    }

    @Test func stopDuringPlanning() async {
        let h = Harness(model: TestModel([.hang]))
        let id = h.engine.submit(instruction: "x")
        await h.until("planning") { h.model.actRequests.count == 1 }
        #expect(measureStop(h, id) < .milliseconds(500))
    }

    @Test func stopDuringARunningToolCancelsItAndNothingRunsAfter() async {
        for _ in 0..<20 {
            let slow = FakeTool("files_zip", hangs: true)
            let after = FakeTool("files_list")
            let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_zip"), Turns.call("files_list")]),
                            tools: [slow, after])
            let id = await h.startApproved()
            await h.until("tool running") { slow.runs == 1 }
            #expect(measureStop(h, id) < .milliseconds(500))
            await h.until("tool saw the cancel") { slow.sawCancellation }
            try? await Task.sleep(for: .milliseconds(20))
            #expect(after.runs == 0)
            #expect(h.logTypes(id).last(where: { $0 == "tool_call" }) != nil)
            #expect(!h.log(id).contains { $0["type"]?.stringValue == "tool_call" && $0["name"]?.stringValue == "files_list" })
        }
    }

    @Test func stopDuringAConfirmation() async {
        let trash = FakeTool("files_trash", effect: .destructive)
        let h = Harness(model: TestModel([Turns.plan(effects: [.destructive]), Turns.call("files_trash")]), tools: [trash])
        let id = await h.startApproved()
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(measureStop(h, id) < .milliseconds(500))
        h.engine.answer(.approve, for: id)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(trash.runs == 0)
    }

    /// C17: a confirmation shows the exact content of the call, from the tool's previewLines.
    @Test func confirmationsShowTheToolsPreviewLines() async {
        let draft = FakeTool("shortcuts_run", effect: .outward, preview: { input in
            ["Run the Shortcut: \(input["name"]?.stringValue ?? "")", "Input: \(input["input"]?.stringValue ?? "")"]
        })
        let h = Harness(model: TestModel([Turns.plan(effects: [.outward], toolsets: ["system"]),
                                          Turns.call("shortcuts_run", ["name": "Post", "input": "Hello\nworld"])]),
                        tools: [draft])
        let id = await h.startApproved()
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(h.snapshot(id)?.pending?.details == ["Run the Shortcut: Post", "Input: Hello\nworld"])
        h.engine.stop(id)
    }

    @Test func stopDuringAFileBatchLetsTheOperationInProgressFinishJournaled() async {
        // A tool that ignores cancellation for its current item, as one file move would. The
        // gate holds that item until after the stop, whatever the timing.
        let dir = TempDir()
        let src = dir.file("a.txt")
        let dst = dir.url.appendingPathComponent("b.txt")
        let inProgress = Latch()
        let move = FakeTool("files_move", effect: .localReversible, gate: inProgress) { _ in
            try? FileManager.default.moveItem(at: src, to: dst)
            return AutopilotToolOutput(content: "moved")
        }
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_move"), Turns.call("files_move")]), tools: [move])
        let id = await h.startApproved()
        await h.until("moving") { move.runs == 1 }
        #expect(measureStop(h, id) < .milliseconds(500))
        inProgress.open()
        await h.until("the move in progress finished") { move.finished == 1 }
        try? await Task.sleep(for: .milliseconds(20))   // a second item would start now if the stop did not hold
        #expect(move.runs == 1)
        #expect(FileManager.default.fileExists(atPath: dst.path))
        #expect(!FileManager.default.fileExists(atPath: src.path))
    }

    @Test func stopDiscardsAPlanAwaitingStartAndStartsTheNextTask() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.plan(), Turns.finish()]))
        let first = h.engine.submit(instruction: "a")
        let second = h.engine.submit(instruction: "b")
        await h.until("plan") { h.state(first) == .awaitingStart }
        h.engine.stop(first)
        await h.until("next") { h.state(second) == .awaitingStart }
    }

    @Test func interruptOnQuit() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(), .hang, Turns.call("files_list")]), tools: [list])
        let id = await h.startApproved()
        let queued = h.engine.submit(instruction: "later")
        await h.until("streaming") { h.model.actRequests.count == 2 }
        h.engine.interruptAll()
        #expect(h.state(id) == .done(.interrupted))
        #expect(h.state(queued) == .done(.interrupted))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(list.runs == 0)
        #expect(h.log(id).last?["outcome"]?.stringValue == "interrupted")
    }

    @Test func pauseFinishesTheCallInFlightThenHolds() async {
        // The gate keeps the first call in flight until the pause is in, whatever the timing.
        let inFlight = Latch()
        let first = FakeTool("files_stat", gate: inFlight)
        let second = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_stat"), Turns.call("files_list"), Turns.finish()]),
                        tools: [first, second])
        let id = await h.startApproved()
        await h.until("first running") { first.runs == 1 }
        h.engine.pause(id)
        #expect(h.state(id) == .paused)
        inFlight.open()
        await h.until("the call in flight finished") { first.finished == 1 }
        try? await Task.sleep(for: .milliseconds(50))   // the next turn would start now if the pause did not hold
        #expect(second.runs == 0)
        #expect(h.model.actRequests.count == 2)
        #expect(h.state(id) == .paused)
        h.engine.resume(id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(second.runs == 1)
    }
}

/// A busy actor for the budget tests: `files_list` with a new input each turn, `step_done`
/// after ten calls, through a plan of twelve read steps (so no detector fires first).
func busyActor(usage: Usage = Usage(inputTokens: 100, outputTokens: 20)) -> @Sendable (AutopilotModelRequest) -> AutopilotModelTurn {
    { request in
        let turn = (request.messages.count - 1) / 2
        if turn == 10 { return Turns.doneTurn(usage: usage) }
        return ScriptedAutopilotModel.toolTurn("files_list", ["n": .int(Int64(turn))], usage: usage)
    }
}

let twelveReadSteps = Turns.plan(apps: Array(repeating: nil, count: 12), effects: Array(repeating: .read, count: 12))

/// Budgets (10A.4, 10A.7 item 9).
@MainActor @Suite(.timeLimit(.minutes(5))) struct BudgetTests {
    /// The Settings pane writes the budgets under these exact names (QalmAutopilotUITests
    /// `theBudgetControlsWriteTheNamesTheEngineReads`); the engine must read the same ones.
    @Test func budgetsComeFromTheSharedSettingNames() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([twelveReadSteps], whenExhausted: busyActor()), tools: [list])
        h.settings.set(SettingKey<Int>("autopilot.budget.toolRounds", default: 0), 6)
        h.settings.set(SettingKey<Double>("autopilot.budget.activeSeconds", default: 0), 600)
        h.settings.set(SettingKey<Double>("autopilot.budget.taskUSD", default: 0), 2)
        h.settings.set(SettingKey<Double>("autopilot.budget.dailyUSD", default: 0), 20)
        #expect(h.engine.budgetRounds == 6 && h.engine.budgetSeconds == 600)
        #expect(h.engine.budgetTaskUSD == 2 && h.engine.budgetDailyUSD == 20)
        let id = await h.startApproved()
        await h.until("budget pause") { h.state(id) == .awaitingUser(.budget) }
        #expect(h.snapshot(id)?.toolRounds == 6)
        h.engine.stop(id)
    }

    @Test func aBusyModelPausesAtTwentyFiveRoundsAndCostMatchesUsage() async {
        let list = FakeTool("files_list")
        let usage = Usage(inputTokens: 1000, outputTokens: 200, cacheReadInputTokens: 5000, cacheCreationInputTokens: 300)
        let h = Harness(model: TestModel([twelveReadSteps], whenExhausted: busyActor(usage: usage)), tools: [list])
        h.settings.set(.autopilotTaskUSD, 5)
        let id = await h.startApproved()
        await h.until("budget pause") { h.state(id) == .awaitingUser(.budget) }
        let snap = h.snapshot(id)!
        #expect(snap.toolRounds == 25)
        #expect(list.runs == 25)
        #expect(snap.pending?.prompt == "Continue for 10 more steps?")

        // Cost = sum of usage x the price table, per model: the plan, 25 calls and 2 step_done turns.
        let prices = AutopilotPriceTable.defaults
        #expect(h.model.stepRequests.count == 27)
        let plan = prices.cost(of: Usage(inputTokens: 100, outputTokens: 20), model: "claude-opus-5-5")
        let turn = prices.cost(of: usage, model: "claude-opus-5-5")
        #expect(abs(snap.costUSD - (plan + 27 * turn)) < 1e-9)
        #expect(snap.usage.inputTokens == 100 + 27 * 1000)
        #expect(h.model.verifyRequests.isEmpty)   // read steps without a post-condition need no verifier

        h.engine.answer(.choice("Continue"), for: id)
        await h.until("second pause") { h.state(id) == .awaitingUser(.budget) && h.snapshot(id)?.toolRounds == 35 }
        h.engine.answer(.decline, for: id)
        await h.until("partial") { h.state(id) == .done(.partial) }
        #expect(list.runs == 35)
    }

    @Test func costCeilingPauses() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([twelveReadSteps], whenExhausted: busyActor(usage: Usage(inputTokens: 50_000, outputTokens: 2_000))),
                        tools: [list])
        let id = await h.startApproved()
        // 30% of the $0.50 is spent before the first step is verified: burn without progress asks first.
        await h.until("burn") { h.state(id) == .awaitingUser(.budget) }
        #expect(h.snapshot(id)?.pending?.prompt == "A background task has not finished a step yet. Continue?")
        h.engine.answer(.choice("Continue"), for: id)
        await h.until("budget") { h.state(id) == .awaitingUser(.budget) && h.snapshot(id)?.pending?.prompt.hasPrefix("Continue for") == true }
        // Each round costs $0.30; the $0.50 ceiling is crossed after the second model turn.
        #expect(h.snapshot(id)!.costUSD >= 0.5)
        #expect(h.snapshot(id)!.toolRounds < 25)
        #expect(h.snapshot(id)!.pending?.details.first?.contains("$0.50") == true)
        h.engine.stop(id)
    }

    @Test func dailyCeilingPauses() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_list")]), tools: [FakeTool("files_list")])
        h.settings.set(AutopilotSettings.dailySpend, DailySpend(day: DailySpend.dayKey(for: Date()), usd: 5.0))
        let id = await h.startApproved()
        await h.until("budget") { h.state(id) == .awaitingUser(.budget) }
        #expect(h.snapshot(id)!.pending?.details.first?.contains("today") == true)
        h.engine.stop(id)
    }
}
