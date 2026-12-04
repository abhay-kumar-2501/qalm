import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

/// A tool whose output changes from call to call.
private func sequence(_ outputs: [AutopilotToolOutput]) -> @Sendable (JSON) -> AutopilotToolOutput {
    let index = Mutex(0)
    return { _ in
        let i = index.withLock { i in defer { i += 1 }; return i }
        return outputs[min(i, outputs.count - 1)]
    }
}

private func isGoal(_ request: AutopilotModelRequest) -> Bool {
    (request.messages.first?["content"]?.stringValue ?? "").contains("The user asked")
}

private let pass = #"{"verdict": "pass", "evidence": "ok", "missing": []}"#

/// Journals what it makes, as the real tools do.
private final class Maker: AutopilotTool {
    /// Inside the harness's allowed root: Undo re-checks journal paths against the scope (L11).
    let folder: URL
    init(folder: URL) { self.folder = folder }
    private let list = Mutex<[URL]>([])
    let name = "files_make_folder"
    let description = "make"
    let inputSchema: JSON = ["type": "object"]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    var made: [URL] { list.withLock { $0 } }
    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let url = folder.appendingPathComponent("made-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: url.path, contents: Data())
        scope.journal.record(.created(url))
        list.withLock { $0.append(url) }
        return AutopilotToolOutput(content: "made")
    }
}

/// Failure classification and recovery (PRD 6.3).
@MainActor @Suite(.timeLimit(.minutes(5))) struct RecoveryTests {
    @Test func aTransientReadErrorIsRetriedWithBackoff() async {
        let list = FakeTool("files_list", output: sequence([.error("The Finder timed out."), .error("The Finder timed out."),
                                                            AutopilotToolOutput(content: "a.png")]))
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), Turns.call("files_list"), Turns.done()]), tools: [list])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(list.runs == 3)
        let result = toolResults(h.model.stepRequests[1])[0]
        #expect(result["is_error"] == nil && resultText(result) == "a.png")
        #expect(h.log(id).filter { $0["type"]?.stringValue == "retry" && $0["class"]?.stringValue == "transient" }.count == 2)
    }

    @Test func aTransientChangeIsNeverRetriedBlind() async {
        let move = FakeTool("files_move", effect: .localReversible, output: { _ in .error("Finder timed out.") })
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_move"), Turns.finish("Could not.", outcome: "failed")]), tools: [move])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.failed) }
        #expect(move.runs == 1)
        #expect(toolResults(h.model.stepRequests[1])[0]["is_error"] == true)
    }

    @Test func aTransientAPIErrorIsRetried() async {
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), .fail(.api(.network("connection dropped"))), Turns.done()]))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.log(id).contains { $0["type"]?.stringValue == "retry" && $0["purpose"]?.stringValue == "act" })
    }

    @Test func aGroundingMissReobservesThenSwitchesSurfaceByReplanning() async {
        let stale = AutopilotToolOutput.error("Node 3 is not in the latest snapshot. Take a new ax_snapshot.")
        let press = FakeTool("press_thing", effect: .localReversible, output: { _ in stale })
        let h = Harness(model: TestModel([Turns.call("press_thing", ["node": 3]), Turns.call("press_thing", ["node": 4]), Turns.done()],
                                         plans: [Turns.plan(toolsets: ["system"]), Turns.plan(toolsets: ["system"])]),
                        tools: [press])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        // First miss: an operator note to re-observe.
        let second = h.model.stepRequests[1]
        #expect(second.messages.last?["role"]?.stringValue == "system")
        #expect(second.messages.last?["content"]?.stringValue?.contains("Re-observe first") == true)
        // Second miss: back to the planner, asking for another surface.
        let replan = h.model.planRequests[1].messages[0]["content"]?.stringValue ?? ""
        #expect(replan.contains("groundingMiss") && replan.contains("different surface"))
        #expect(h.snapshot(id)?.plan?.revision == 1)
    }

    @Test func aWrongEffectIsUndoneRetriedOnceThenReplanned() async {
        let dir = TempDir()
        let maker = Maker(folder: dir.folder("Root"))
        let stepChecks = Mutex(0)
        let model = TestModel([Turns.call("files_make_folder"), Turns.done(), Turns.call("files_make_folder"), Turns.done(), Turns.done()],
                              plans: [Turns.plan(), Turns.plan()],
                              verify: { request in
                                  if isGoal(request) { return pass }
                                  let n = stepChecks.withLock { n in n += 1; return n }
                                  return n <= 2 ? #"{"verdict": "fail", "evidence": "the folder is empty", "missing": ["the folder"]}"# : pass
                              })
        let h = Harness(model: model, tools: [maker], dir: dir)
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let first = resultText(toolResults(h.model.stepRequests[2])[0])
        #expect(first.contains("did not verify") && first.contains("undone") && first.contains("Try a different route"))
        #expect(h.log(id).filter { $0["type"]?.stringValue == "recovery" && $0["class"]?.stringValue == "wrongEffect" && $0["count"] != nil }.count == 2)
        // Both attempts were rolled back before going on.
        #expect(maker.made.count == 2)
        #expect(maker.made.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let replan = h.model.planRequests[1].messages[0]["content"]?.stringValue ?? ""
        #expect(replan.contains("wrongEffect"))
        #expect(h.log(id).contains { $0["type"]?.stringValue == "step_undo" })
    }

    @Test func anEnvironmentBlockHandsOffAndIsNeverRetried() async {
        let open = FakeTool("press_thing", effect: .localReversible, output: { _ in .error("Sign in to continue with your Apple Account.") })
        let h = Harness(model: TestModel([Turns.plan(toolsets: ["system"]), Turns.call("press_thing"), Turns.done()]), tools: [open])
        let id = await h.startApproved()
        await h.until("handoff") { h.state(id) == .awaitingUser(.handover) }
        #expect(h.snapshot(id)?.pending?.requestKind == .handoff(kind: "signIn"))   // the hand-off table (PRD 8.6)
        #expect(open.runs == 1)
        let noticeID = "autopilot.needsYou.\(id.rawValue)"
        #expect(h.notices.shown.contains { $0.id == noticeID })
        #expect(!h.notices.dismissed.contains(noticeID))
        h.engine.answer(.choice("Continue"), for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(open.runs == 1)
        #expect(resultText(toolResults(h.model.stepRequests[1])[0]).contains("did this part themselves"))
        #expect(h.notices.dismissed.contains(noticeID), "the needs-you notice goes away once the user answers")
    }

    @Test func reachingTheReplanLimitIsToldToTheActor() async {
        let replan = Turns.call("request_replan", ["reason": "Not as planned."])
        let h = Harness(model: TestModel([Turns.plan(), replan, Turns.plan(), replan, Turns.plan(), replan,
                                          Turns.finish("Gave up.", outcome: "partial")]))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.partial) }
        #expect(h.model.planRequests.count == 3)
        let last = resultText(toolResults(h.model.stepRequests.last!)[0])
        #expect(last.contains("already re-planned 2 times"))
    }

    @Test func maxTokensGetsOneContinue() async {
        let cut = ScriptedAutopilotModel.textTurn("I will now", stopReason: "max_tokens")
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), .turn(cut), Turns.done()]))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.model.stepRequests[1].messages.last?["content"]?.stringValue?.contains("cut off") == true)
    }

    @Test func classification() {
        #expect(FailureClassifier.classify(toolError: "The app timed out") == .transient)
        #expect(FailureClassifier.classify(toolError: "Node 4 is not in the latest snapshot. Take a new ax_snapshot.") == .groundingMiss)
        #expect(FailureClassifier.classify(toolError: "There is no pressable element at that point.") == .groundingMiss)
        #expect(FailureClassifier.classify(toolError: "Refused: outside the folders a background task may use") == .policyBlock)
        #expect(FailureClassifier.classify(toolError: "Sign in to continue") == .environmentBlock)
        #expect(FailureClassifier.classify(toolError: "INVALID_INPUT: name is required") == nil)
        #expect(FailureClassifier.isTransient(.api(status: 503, type: nil, message: "")))
        #expect(FailureClassifier.isTransient(.network("dropped")))
        #expect(!FailureClassifier.isTransient(.missingKey))
        #expect(!FailureClassifier.isTransient(.api(status: 400, type: "invalid_request_error", message: "")))
    }
}

/// Loop and stall detection (PRD 6.4), against scripted looping models.
@MainActor @Suite(.timeLimit(.minutes(5))) struct DetectorTests {
    private func stalls(_ h: Harness, _ id: TaskID) -> [String] {
        h.log(id).filter { $0["type"]?.stringValue == "stall" }.compactMap { $0["kind"]?.stringValue }
    }

    @Test func aRepeatedCallGetsANoteThenAReplanThenTheUserIsAsked() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([], whenExhausted: { _ in ScriptedAutopilotModel.toolTurn("files_list", ["folder": "x"]) },
                                         plans: [Turns.plan(effects: [.read]), Turns.plan(effects: [.read])]),
                        tools: [list])
        let id = await h.startApproved()
        await h.until("stuck") { h.state(id) == .awaitingUser(.question) }
        #expect(h.snapshot(id)?.pending?.prompt.contains("stuck") == true)
        #expect(h.snapshot(id)?.pending?.choices == ["Try again", "Skip it", "Stop"])
        #expect(stalls(h, id) == ["repeatedCall", "repeatedCall"])
        #expect(h.model.planRequests.count == 2)          // one forced re-plan, then the second stall asks
        #expect(list.runs == 8)                            // four per conversation
        // The third identical call brought an operator note.
        #expect(h.model.stepRequests[3].messages.last?["role"]?.stringValue == "system")
        h.engine.answer(.choice("Skip it"), for: id)
        await h.until("partial") { h.state(id) == .done(.partial) }
        #expect(h.snapshot(id)?.plan?.steps.first?.status == .skipped)
    }

    @Test func aFrozenObservationForcesAReplan() async {
        let list = FakeTool("files_list") { _ in AutopilotToolOutput(content: "a.png, b.png") }
        let move = FakeTool("files_move", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.call("files_list"), Turns.call("files_move", ["n": 1]), Turns.call("files_move", ["n": 2]),
                                          Turns.call("files_move", ["n": 3]), Turns.call("files_list"), Turns.done()],
                                         plans: [Turns.plan(), Turns.plan()]),
                        tools: [list, move])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(stalls(h, id) == ["frozenObservation"])
        #expect(h.model.planRequests[1].messages[0]["content"]?.stringValue?.contains("did not change after three changing actions") == true)
    }

    @Test func pingPongForcesAReplan() async {
        let list = FakeTool("files_list")
        let stat = FakeTool("files_stat")
        let h = Harness(model: TestModel([Turns.call("files_list", ["a": 1]), Turns.call("files_stat", ["b": 1]), Turns.call("files_list", ["a": 1]),
                                          Turns.call("files_stat", ["b": 1]), Turns.done()],
                                         plans: [Turns.plan(effects: [.read]), Turns.plan(effects: [.read])]),
                        tools: [list, stat])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(stalls(h, id) == ["pingPong"])
        #expect(h.model.planRequests.count == 2)
    }

    @Test func aStepOverrunForcesAReplanThenAsks() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([], whenExhausted: { request in
            ScriptedAutopilotModel.toolTurn("files_list", ["n": .int(Int64(request.messages.count))])
        }, plans: [Turns.plan(effects: [.read]), Turns.plan(effects: [.read])]), tools: [list])
        h.settings.set(.autopilotToolRounds, 100)
        let id = await h.startApproved()
        await h.until("stuck") { h.state(id) == .awaitingUser(.question) }
        #expect(stalls(h, id) == ["stepOverrun", "stepOverrun"])
        #expect(list.runs == 24)   // the allowance, twice
        h.engine.stop(id)
    }

    @Test func burnWithoutProgressPausesAndAsks() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(effects: [.read])], whenExhausted: { request in
            ScriptedAutopilotModel.toolTurn("files_list", ["n": .int(Int64(request.messages.count))], usage: Usage(inputTokens: 20_000, outputTokens: 500))
        }), tools: [list])
        let id = await h.startApproved()
        await h.until("asks") { h.state(id) == .awaitingUser(.budget) }
        #expect(h.snapshot(id)?.pending?.prompt == "A background task has not finished a step yet. Continue?")
        #expect(stalls(h, id) == ["burnWithoutProgress"])
        h.engine.answer(.choice("Stop"), for: id)
        await h.until("partial") { h.state(id) == .done(.partial) }
    }

    // MARK: The detector itself

    @Test func theDetectorRules() {
        var d = StallDetector()
        #expect(d.record(tool: "a", input: ["x": 1], changing: false, output: "o") == .none)
        #expect(d.record(tool: "a", input: ["x": 1], changing: false, output: "o") == .none)
        guard case .note = d.record(tool: "a", input: ["x": 1], changing: false, output: "o") else { Issue.record("no note"); return }
        #expect(d.record(tool: "a", input: ["x": 1], changing: false, output: "o") == .stall(.repeatedCall))

        var p = StallDetector()
        _ = p.record(tool: "a", input: [:], changing: true, output: nil)
        _ = p.record(tool: "b", input: [:], changing: true, output: nil)
        _ = p.record(tool: "a", input: [:], changing: true, output: nil)
        #expect(p.record(tool: "b", input: [:], changing: true, output: nil) == .stall(.pingPong))

        var f = StallDetector()
        _ = f.record(tool: "look", input: [:], changing: false, output: "same")
        for n in 1...3 { _ = f.record(tool: "act", input: ["n": .int(Int64(n))], changing: true, output: nil) }
        #expect(f.record(tool: "look", input: [:], changing: false, output: "same") == .stall(.frozenObservation))

        var g = StallDetector()
        _ = g.record(tool: "look", input: [:], changing: false, output: "before")
        for n in 1...3 { _ = g.record(tool: "act", input: ["n": .int(Int64(n))], changing: true, output: nil) }
        #expect(g.record(tool: "look", input: [:], changing: false, output: "after") == .none)
    }
}
