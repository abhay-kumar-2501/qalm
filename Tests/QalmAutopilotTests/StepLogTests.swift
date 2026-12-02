import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// The typed step log the task panel shows (10A.2), built from the audit log.
@MainActor @Suite(.timeLimit(.minutes(5))) struct StepLogTests {
    @Test func aTaskRunBecomesStepsConfirmationsAndUsage() async {
        let trash = FakeTool("files_trash", effect: .destructive, output: { _ in AutopilotToolOutput(content: "trashed 2") },
                             preview: { _ in ["To the Trash: ~/a.txt", "To the Trash: ~/b.txt"] })
        let h = Harness(model: TestModel([Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": ["a", "b"]]),
                                          Turns.finish("Trashed 2 files.")]), tools: [trash])
        let id = await h.startApproved("trash a and b")
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        h.engine.answer(.choice("Allow"), for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }

        let log = await h.engine.stepLog(for: id)
        #expect(log.map(\.id) == Array(0..<log.count))
        #expect(log.first?.kind == .instruction && log.first?.result == "trash a and b")
        let plan = log.first { $0.kind == .plan }
        #expect(plan?.details == ["1. Step 1"])
        let step = log.first { $0.kind == .step }
        #expect(step?.tool == "files_trash" && step?.step == 1 && step?.tier == .directAPI)
        #expect(step?.result == "trashed 2" && step?.isError == false && step?.durationMS != nil)
        #expect(step?.arguments == #"paths: ["a","b"]"#)
        #expect(step?.inputTokens != nil && step?.costUSD != nil)
        let confirmation = log.first { $0.kind == .confirmation }
        #expect(confirmation?.details == ["To the Trash: ~/a.txt", "To the Trash: ~/b.txt"])
        #expect(confirmation?.answer == "choice: Allow")
        #expect(log.last?.result.contains("Trashed 2 files.") == true)
        #expect(!log.contains { $0.result.hasPrefix("running") })            // state changes are left out
        #expect(await h.engine.stepLog(for: TaskID()).isEmpty)
    }

    @Test func screenshotsAttachToTheirStepAndErrorsStandOut() {
        let records: [[String: JSON]] = [
            ["type": "model_turn", "usage": ["input_tokens": 10, "output_tokens": 2], "cost_usd": .double(0.5), "tool_calls": ["window_screenshot"], "text": ""],
            ["type": "tool_call", "name": "window_screenshot", "describe": "Screenshot Preview", "tier": 3, "input": ["app": "Preview"]],
            ["type": "tool_result", "name": "window_screenshot", "content": "ok", "is_error": false, "duration_ms": .double(12.4)],
            ["type": "screenshot", "file": "screenshot-01.jpg"],
            ["type": "model_turn", "usage": ["input_tokens": 5, "output_tokens": 1], "cost_usd": .double(0.75), "tool_calls": [], "text": "Done"],
            ["type": "tool_call", "name": "nope", "error": "unknown tool"],
            ["type": "error", "message": "rate limited"],
            ["type": "state", "state": "running"],
        ]
        let log = AuditStepLog.entries(from: records)
        #expect(log.map(\.kind) == [.step, .usage, .step, .error])
        #expect(log[0].screenshots == ["screenshot-01.jpg"] && log[0].tier == .vision && log[0].durationMS == 12)
        #expect(log[0].inputTokens == 10 && log[0].costUSD == 0.5)
        #expect(log[1].costUSD == 0.25 && log[1].result == "Done")
        #expect(log[2].isError && log[2].result == "unknown tool")
        #expect(log[3].isError && log[3].result == "rate limited")
    }
}
