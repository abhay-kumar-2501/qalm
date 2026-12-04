import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// `autopilot.runSaved` (10B.3): the shape Automations call, and it never bypasses the plan card.
@MainActor @Suite(.timeLimit(.minutes(5))) struct RunSavedVerbTests {
    @Test func theShapeAutomationsCall() throws {
        let verb = RunSavedVerb.make(autopilot: { NoAutopilot() })
        #expect(verb.id == "autopilot.runSaved" && verb.feature == .autopilot)
        #expect(verb.parameters.map(\.name) == ["task"] && verb.parameters.first?.isRequired == true)
        if case .text = verb.parameters[0].kind {} else { Issue.record("task must be text") }
        #expect(verb.effect(["task": .text("x")]) == .outward)
        #expect(verb.validate(["task": .text("Tidy Downloads")]).isEmpty)
        try VerbSignatureSync.check([verb], prefix: "autopilot.")
    }

    @Test func itQueuesTheTaskAndLeavesThePlanCardToTheUser() async {
        let h = Harness(model: TestModel([Turns.plan(), Turns.finish()]))
        let outcome = RunSavedVerb.run(["task": .text("Tidy the Downloads folder")], autopilot: h.engine)
        guard case .done = outcome else { Issue.record("expected done, got \(outcome)"); return }
        let id = h.engine.tasks[0].id
        #expect(h.engine.tasks[0].instruction == "Tidy the Downloads folder")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(h.state(id) == .awaitingStart)                    // nobody approved it
        h.engine.stop(id)
    }

    @Test func emptyTasksAndAnAutopilotThatIsOffFail() async {
        #expect(RunSavedVerb.run(["task": .text("  ")], autopilot: NoAutopilot()) == .failed("the task is empty"))
        guard case .failed(let why) = RunSavedVerb.run(["task": .text("Tidy")], autopilot: NoAutopilot()) else {
            Issue.record("expected failed"); return
        }
        #expect(why.contains("Background tasks are off"))
        let describe = await RunSavedVerb.make(autopilot: { NoAutopilot() }).describe(["task": .text("Tidy")])
        #expect(describe.contains("Tidy") && describe.contains("plan"))
    }
}
