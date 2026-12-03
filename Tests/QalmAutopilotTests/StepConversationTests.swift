import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// Step conversations (PRD 4.3 "Act", 4.4, 4.6), the blackboard, parallel reads and the goal check.
@MainActor @Suite(.timeLimit(.minutes(5))) struct StepConversationTests {
    private func text(_ request: AutopilotModelRequest, _ index: Int = 0) -> String {
        request.messages[index]["content"]?.stringValue ?? ""
    }

    @Test func eachStepHasItsOwnConversationAndTheyNeverMix() async throws {
        let list = FakeTool("files_list") { _ in AutopilotToolOutput(content: "a.png, b.png") }
        let notes = FakeTool("notes_create", effect: .localReversible)
        let plan = Turns.plan(apps: [nil, "com.apple.Notes", nil], effects: [.read, .localReversible, .read],
                              produces: [["shots"], [], []], dependsOn: [[], [1], []])
        let h = Harness(model: TestModel([plan, Turns.call("files_list"), Turns.done("Listed.", outputs: ["shots": "a.png, b.png"]),
                                          Turns.call("notes_create", ["title": "Shots"]), Turns.done("Noted."),
                                          Turns.call("files_list", ["folder": "x"]), Turns.done("Listed again.")]),
                        tools: [list, notes])
        let id = await h.startApproved("note my screenshots")
        await h.until("done") { h.state(id) == .done(.succeeded) }

        let steps = h.model.stepRequests
        #expect(steps.count == 6)   // two requests per step: the brief, then the turn after its call
        // Every step starts fresh: only its brief, nothing of another step.
        for first in [steps[0], steps[2], steps[4]] { #expect(first.messages.count == 1) }
        let firstIDs = steps[1].messages.flatMap { $0["content"]?.arrayValue ?? [] }.compactMap { $0["id"]?.stringValue }
        for later in steps[2...] {
            let ids = later.messages.flatMap { $0["content"]?.arrayValue ?? [] }.compactMap { $0["id"]?.stringValue ?? $0["tool_use_id"]?.stringValue }
            #expect(Set(ids).isDisjoint(with: firstIDs))
        }
        // Within a step the conversation is append-only.
        #expect(steps[3].messages.prefix(steps[2].messages.count) == steps[2].messages[...])
        // One model per conversation: the planner and the actor never share one, the verifier is fresh.
        #expect(h.model.actRequests[0].purpose == .plan)
        #expect(steps.allSatisfy { $0.purpose == .act })
        #expect(h.model.helpers.allSatisfy { $0.messages.count == 1 && $0.tools.isEmpty })
        // The system prompt is frozen (no date, the same for every step); volatile values are in the brief.
        #expect(Set(steps.map(\.system)).count == 1)
        #expect(!steps[0].system.contains("Today is"))
        #expect(text(steps[0]).contains("Today is") && text(steps[0]).contains("note my screenshots"))
        // Each step's fixed tool set.
        #expect(steps[0].tools.compactMap { $0["name"]?.stringValue } == ["files_list", "step_done", "ask_user", "request_replan", "finish", "handoff"])
        #expect(steps[2].tools.compactMap { $0["name"]?.stringValue } == ["files_list", "notes_create", "step_done", "ask_user", "request_replan", "finish", "handoff"])
        // The blackboard: step 2 depends on step 1 and gets its value; step 3 does not.
        #expect(text(steps[2]).contains("- shots: a.png, b.png"))
        #expect(text(steps[2]).contains("1. Step 1: Listed."))
        #expect(!text(steps[4]).contains("shots:"))
        #expect(h.snapshot(id)?.plan?.steps.map(\.status) == [.verified, .verified, .verified])
    }

    @Test func undeclaredOutputsAreIgnored() async {
        let h = Harness(model: TestModel([Turns.plan(effects: [.read], produces: [["shots"]]),
                                          Turns.done(outputs: ["shots": "a", "extra": "b"])]))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.log(id).first { $0["type"]?.stringValue == "step_done" }?["ignored"] == ["extra"])
    }

    @Test func aMissingDeclaredOutputDoesNotVerifyABlackboardStep() async {
        let plan = Turns.plan(effects: [.read], postconditions: [["kind": "blackboardHas", "key": "thread"]], produces: [["thread"]])
        let h = Harness(model: TestModel([plan, Turns.done(), Turns.done(outputs: ["thread": #"{"id": "M1"}"#])], verify: { request in
            (request.messages.first?["content"]?.stringValue ?? "").contains("The user asked")
                ? #"{"verdict": "pass", "evidence": "ok", "missing": []}"#
                : #"{"verdict": "fail", "evidence": "no thread was found", "missing": ["thread"]}"#
        }))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        // The first claim wrote nothing: code could not read it and the verifier said fail.
        #expect(resultText(toolResults(h.model.stepRequests[1])[0]).contains("did not verify"))
        // The second wrote the value: code checked it.
        #expect(h.log(id).contains { $0["type"]?.stringValue == "verify" && $0["mode"]?.stringValue == "step"
            && $0["result"]?.stringValue == "holds" })
    }

    @Test func valuesDerivedFromUntrustedContentStayMarkedInLaterBriefs() async {
        let mail = FakeTool("mail_find") { _ in
            AutopilotToolOutput(content: "From: Prof. L <lindqvist@uni.example>", untrusted: true, source: "mail: Deadline")
        }
        let plan = Turns.plan(apps: ["com.apple.mail", "com.apple.mail"], effects: [.read, .read], produces: [["sender"], []], dependsOn: [[], [1]])
        let h = Harness(model: TestModel([plan, Turns.call("mail_find"), Turns.done(outputs: ["sender": "lindqvist@uni.example"]), Turns.done()]),
                        tools: [mail])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let brief = text(h.model.stepRequests[2])
        #expect(brief.contains(#""untrusted":true"#))
        #expect(brief.contains("mail: Deadline"))
    }

    // MARK: Parallel reads

    @Test func readOnlyCallsOfOneTurnRunInParallelAndChangesAfterThemInOrder() async {
        let gateA = Latch(), gateB = Latch()
        let a = FakeTool("files_list", gate: gateA)
        let b = FakeTool("files_stat", gate: gateB)
        let move = FakeTool("files_move", effect: .localReversible)
        let turn = Turns.calls([("files_list", [:]), ("files_stat", ["path": "x"]), ("files_move", ["to": "y"])])
        let h = Harness(model: TestModel([Turns.plan(), turn, Turns.done()]), tools: [a, b, move])
        let id = await h.startApproved()
        // Both reads are running at once, each held by its gate.
        await h.until("both reads running") { a.runs == 1 && b.runs == 1 }
        #expect(move.runs == 0)
        gateB.open()
        await h.until("b finished") { b.finished == 1 }
        #expect(move.runs == 0)
        gateA.open()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(move.runs == 1)
        // Results come back in the order of the calls.
        let results = toolResults(h.model.stepRequests[1])
        #expect(results.count == 3)
        #expect(h.log(id).contains { $0["type"]?.stringValue == "parallel" && $0["tools"] == ["files_list", "files_stat"] })
    }

    @Test func changingCallsNeverRunInParallel() async {
        let gate = Latch()
        let first = FakeTool("files_move", effect: .localReversible, gate: gate)
        let second = FakeTool("files_copy", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.calls([("files_move", [:]), ("files_copy", [:])]), Turns.done()]),
                        tools: [first, second])
        let id = await h.startApproved()
        await h.until("first running") { first.runs == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(second.runs == 0)
        gate.open()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(second.runs == 1)
    }

    @Test func stopDuringParallelReadsCancelsThem() async {
        let a = FakeTool("files_list", hangs: true)
        let b = FakeTool("files_stat", hangs: true)
        let h = Harness(model: TestModel([Turns.plan(), Turns.calls([("files_list", [:]), ("files_stat", [:])])]), tools: [a, b])
        let id = await h.startApproved()
        await h.until("running") { a.runs == 1 && b.runs == 1 }
        let clock = ContinuousClock()
        let start = clock.now
        h.engine.stop(id)
        #expect(h.state(id) == .done(.stopped))
        #expect(clock.now - start < .milliseconds(500))
        await h.until("cancelled") { a.sawCancellation && b.sawCancellation }
    }

    // MARK: Goal check

    @Test func theGoalCheckJudgesTheUsersOwnWords() async {
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), Turns.finish("Listed.")]))
        let id = await h.startApproved("list the PDFs on my Desktop")
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let goal = h.model.verifyRequests.last
        #expect(goal?.messages.first?["content"]?.stringValue?.contains("The user asked: list the PDFs on my Desktop") == true)
        #expect(h.log(id).contains { $0["type"]?.stringValue == "goal_check" && $0["mode"]?.stringValue == "verifier" })
    }

    @Test func aFailingGoalCheckIsPartialNotSucceeded() async {
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), Turns.finish("Listed.")], verify: { request in
            (request.messages.first?["content"]?.stringValue ?? "").contains("The user asked")
                ? #"{"verdict": "fail", "evidence": "only half the PDFs", "missing": ["the rest"]}"#
                : #"{"verdict": "pass", "evidence": "ok", "missing": []}"#
        }))
        let id = await h.startApproved()
        await h.until("partial") { h.state(id) == .done(.partial) }
        #expect(h.snapshot(id)?.summary?.contains("The final check found the task incomplete: only half the PDFs") == true)
    }

    @Test func driftAfterAStepIsCaughtByTheGoalCheck() async {
        let dir = TempDir()
        let made = dir.file("made.txt")
        let copy = FakeTool("files_copy", effect: .localReversible) { _ in AutopilotToolOutput(content: "copied", resultLinks: [made.path]) }
        let list = FakeTool("files_list") { _ in
            try? FileManager.default.removeItem(at: made)   // something else removed it after step 1 verified
            return AutopilotToolOutput(content: "listed")
        }
        let h = Harness(model: TestModel([Turns.plan(apps: [nil, nil], effects: [.localReversible, .read]),
                                          Turns.call("files_copy"), Turns.done(), Turns.call("files_list"), Turns.done("All set.")]),
                        tools: [copy, list])
        let id = await h.startApproved()
        await h.until("partial") { h.state(id) == .done(.partial) }
        #expect(h.snapshot(id)?.summary?.contains("changed afterwards") == true)
        #expect(h.model.verifyRequests.isEmpty)   // drift ends it before the goal verifier
    }

    @Test func aFinishThatSaysPartialSkipsTheGoalCheck() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.finish("Could not find it.", outcome: "partial")]))
        let id = await h.startApproved()
        await h.until("partial") { h.state(id) == .done(.partial) }
        #expect(h.model.verifyRequests.isEmpty)
    }

    @Test func finishEndsTheTaskEarlyAndSkipsTheRest() async {
        let h = Harness(model: TestModel([Turns.plan(apps: [nil, nil, nil], effects: [.read, .read, .read]), Turns.finish("Nothing to do.")]))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.snapshot(id)?.plan?.steps.map(\.status) == [.verified, .skipped, .skipped])
        #expect(h.model.stepRequests.count == 1)
    }

    // MARK: Cache

    @Test func cacheReadsAreLoggedAndTheHitRateCountsTurnsAfterTheFirst() async {
        let first = ScriptedAutopilotModel.toolTurn("files_list", [:], usage: Usage(inputTokens: 3000, outputTokens: 20, cacheCreationInputTokens: 3000))
        let second = Turns.doneTurn(usage: Usage(inputTokens: 100, outputTokens: 20, cacheReadInputTokens: 900))
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), .turn(first), .turn(second)]), tools: [FakeTool("files_list")])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.snapshot(id)?.cacheHitRate == 0.9)
        let turns = h.log(id).filter { $0["type"]?.stringValue == "model_turn" }
        #expect(turns.map { $0["cache_read_input_tokens"]?.intValue } == [0, 900])
    }

    @Test func actAndPlanRequestsCarryTheSystemCacheBreakpoint() {
        for purpose in [AutopilotModelRequest.Purpose.act, .plan] {
            let body = LiveAutopilotModel.messagesRequest(AutopilotModelRequest(purpose: purpose, system: "frozen", messages: []), model: .opus).body
            let block = body["system"]?.arrayValue?.first
            #expect(block?["text"]?.stringValue == "frozen")
            #expect(block?["cache_control"] == ["type": "ephemeral"])
            #expect(body["cache_control"] == ["type": "ephemeral"])
        }
        let verify = LiveAutopilotModel.messagesRequest(AutopilotModelRequest(purpose: .verify, system: "v", messages: []), model: .haiku).body
        #expect(verify["system"]?.stringValue == "v")
    }

    @Test func operatorNotesGoInAsSystemMessages() async {
        let tool = FakeTool("files_list")
        let same = Turns.call("files_list", ["folder": "x"])
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), same, same, same, Turns.done()]), tools: [tool])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let last = h.model.stepRequests.last!
        #expect(last.messages.last?["role"]?.stringValue == "system")
        #expect(last.messages.last?["content"]?.stringValue?.contains("same input three times") == true)
    }
}
