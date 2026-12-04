import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotUI

@Suite struct InstructionDetectorTests {
    @Test func instructionsStartWithAnImperativeVerbAndHaveThreeWords() {
        for query in ["move all screenshots on my Desktop", "Add dinner with Sam Friday at 8", "rename the PDFs in Downloads",
                      "draft a reply to my professor", "open my standup setup", "Summarise my open Safari tabs into a note",
                      "summarize my tabs please", "compress this folder", "play my focus playlist", "make a reminder list",
                      "create a folder called Taxes", "set the volume to 30%", "copy this file somewhere", "organise my Downloads folder",
                      "organize my downloads", "remind me to call Sam", "find last month's invoice"] {
            let match = InstructionDetector.match(query)
            #expect(match?.instruction == query && match?.forced == false, "\(query)")
        }
    }

    @Test func shortQueriesAndOtherVerbsAreNotInstructions() {
        for query in ["move files", "open", "add 2", "weather in Paris today", "what is the capital of France",
                      "send that email to Sam now", "buy more iCloud storage", "safari", "  ", "", "1 + 1 = 2 maybe"] {
            #expect(InstructionDetector.match(query) == nil, "\(query)")
        }
    }

    @Test func theDoPrefixForcesTheRowAndIsStripped() {
        #expect(InstructionDetector.match("do tidy up") == .init(instruction: "tidy up", forced: true))
        #expect(InstructionDetector.match("Do   x") == .init(instruction: "x", forced: true))
        #expect(InstructionDetector.match("do ") == nil)
        #expect(InstructionDetector.match("dont tidy up now") == nil)
        #expect(InstructionDetector.match("done with this one") == nil)
    }

    @Test func sendIsNeverOnTheList() {
        #expect(!InstructionDetector.verbs.contains("send") && !InstructionDetector.verbs.contains("buy") && !InstructionDetector.verbs.contains("pay"))
    }
}

@MainActor @Suite struct CommandProviderTests {
    private func run(_ text: String, app: NSRunningApplication? = nil) async -> (items: [CommandItem], runs: [String]) {
        var runs: [String] = []
        let provider = AutopilotCommandProvider { instruction, _ in runs.append(instruction) }
        var items: [CommandItem] = []
        for await snapshot in provider.results(for: CommandQuery(text: text, sequence: 1)) { items = snapshot }
        for item in items {
            let outcome = await item.action(CommandContext(query: CommandQuery(text: text, sequence: 1), host: StubHost(), targetApp: app))
            if case .dismiss = outcome {} else { Issue.record("expected dismiss") }
        }
        return (items, runs)
    }

    @Test func anInstructionGetsOneRowScoredBetweenTheFallbackAndRealMatches() async {
        let result = await run("move all screenshots on my Desktop into folders")
        #expect(result.items.count == 1)
        let item = result.items[0]
        #expect(item.title == "Run as a background task: move all screenshots on my Desktop into folders")
        #expect(item.score == 0.55 && !item.isFallback && item.id == "autopilot.run:run")
        #expect(result.runs == ["move all screenshots on my Desktop into folders"])
    }

    @Test func ordinaryQueriesGetNoRow() async {
        #expect(await run("safari").items.isEmpty)
        #expect(await run("").items.isEmpty)
    }

    @Test func theDoPrefixRunsTheTextAfterIt() async {
        let result = await run("do clean up my downloads")
        #expect(result.runs == ["clean up my downloads"] && result.items.first?.title == "Run as a background task: clean up my downloads")
    }

    @Test func rankingPutsRealMatchesFirstAndTheAskFallbackLast() {
        let autopilot = AutopilotCommandProvider { _, _ in }.items(for: "move all the files")
        let real = CommandItem(id: "launcher:a", title: "Move", score: 0.9, action: { _ in .dismiss })
        let lower = CommandItem(id: "x:b", title: "other", score: 0.3, action: { _ in .dismiss })
        let ask = CommandItem(id: "claude:ask", title: "Ask Claude", score: 0.1, isFallback: true, action: { _ in .dismiss })
        let merged = CommandRanking.merge([[real], autopilot, [lower], [ask]])
        #expect(merged.map(\.id) == ["launcher:a", "autopilot.run:run", "x:b", "claude:ask"])
    }

    @MainActor final class StubHost: CommandBarHosting {
        func register(_ provider: any CommandProvider) {}
        func unregister(providerID: String) {}
        func show(prefill: String?) {}
        func hide() {}
        var isVisible: Bool { false }
    }
}

@Suite struct PlanApprovalTests {
    private func plan(_ steps: [AutopilotPlanStep], max: ToolEffect = .localReversible) -> AutopilotPlan { Snap.plan(steps, maxEffect: max) }

    @Test func onlyDirectAPITasksWithoutConfirmationsCanSkipTheCard() {
        let easy = plan([Snap.step(1, "a"), Snap.step(2, "b", effect: .read)])
        #expect(PlanApproval.shouldSkipCard(plan: easy, setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: easy, setting: false))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a", tier: .accessibility)]), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a", tier: .vision)]), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a", asks: true)]), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a", effect: .destructive)]), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a", effect: .outward)]), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([Snap.step(1, "a")], max: .destructive), setting: true))
        #expect(!PlanApproval.shouldSkipCard(plan: plan([]), setting: true))
    }
}

@Suite struct PendingPresentationTests {
    private func make(_ reason: AutopilotWaitReason, choices: [String] = []) -> PendingPresentation {
        PendingPresentation.make(for: AutopilotPendingRequest(reason: reason, prompt: "p", choices: choices))
    }

    @Test func confirmationsAllowOrDeclineAndReturnNeverConfirms() {
        let p = make(.confirmation)
        #expect(p.primaryLabel == "Allow" && p.primaryResponse == .answer(.approve))
        #expect(p.secondaryLabel == "Decline" && p.secondaryResponse == .answer(.decline))
        #expect(!p.returnConfirms && !p.allowsText)
    }

    @Test func questionsOfferTheirChoicesAndATextField() {
        let p = make(.question, choices: ["Friday 4 Dec", "Friday 11 Dec"])
        #expect(p.choices == ["Friday 4 Dec", "Friday 11 Dec"] && p.allowsText)
        #expect(p.secondaryResponse == .answer(.decline))
    }

    @Test func handOversContinueOrStop() {
        let p = make(.handover)
        #expect(p.title == "This needs you" && p.primaryLabel == "Continue" && p.secondaryResponse == .stopTask)
    }

    @Test func outOfScopeIsAllowOnceOrStopAndReturnDoesNotAllow() {
        let p = make(.outOfScope)
        #expect(p.primaryLabel == "Allow once" && p.secondaryLabel == "Stop" && p.secondaryResponse == .stopTask && !p.returnConfirms)
    }

    @Test func theBudgetAsksToContinueForTenMoreSteps() {
        let p = make(.budget)
        #expect(p.primaryLabel == "Continue for 10 more steps" && p.primaryResponse == .answer(.approve) && p.secondaryResponse == .stopTask)
    }
}

@Suite struct TaskSectionsTests {
    @Test func groupsRunningQueuedAndFinishedAndCapsThem() {
        var tasks: [AutopilotTaskSnapshot] = [Snap.task(.running), Snap.task(.awaitingUser(.confirmation)), Snap.task(.awaitingStart), Snap.task(.paused), Snap.task(.planning)]
        tasks += (0..<8).map { _ in Snap.task(.queued) }
        tasks += (0..<60).map { _ in Snap.task(.done(.succeeded)) }
        let sections = TaskSections(tasks)
        #expect(sections.running.count == 3 && sections.waiting.count == 2 && sections.queued.count == 8 && sections.finished.count == 50)
        #expect(sections.focus?.state == .awaitingUser(.confirmation))
        #expect(!sections.isEmpty && TaskSections([]).isEmpty)
    }
}

@MainActor @Suite struct IslandContentTests {
    private let handlers = AutopilotIslandContent.Handlers(
        pauseOrResume: { _ in }, stop: { _ in }, answer: { _, _ in }, approvePlan: { _ in }, undo: { _ in }, open: { _ in })

    private func readout(_ activity: Activity) -> String? { if case .text(let text) = activity.readout { text } else { nil } }

    @Test func runningShowsTheStepCounterAndRows() {
        let task = Snap.task(.running, plan: Snap.simplePlan, step: 2)
        let activity = AutopilotIslandContent.running(task, appName: { _ in "Finder" }, handlers)
        #expect(activity.id == "autopilot.running" && activity.kind == .autopilot && activity.lifetime == .ongoing)
        #expect(readout(activity) == "2/3")
        #expect(activity.glyph.symbol == "airplane" && activity.glyph.progress == 1.0 / 3.0)
        let labels = activity.rows.map(\.label)
        #expect(labels == ["Task", "Step", "App", "Tier", "Elapsed", "Cost"])
        #expect(activity.rows.first { $0.label == "App" }?.value == "Finder" && activity.rows.first { $0.label == "Tier" }?.value == "API")
        #expect(activity.rows.first { $0.label == "Cost" }?.value == "$0.042")
        #expect(activity.actions.map(\.title) == ["Pause", "Stop", "Open"])
    }

    @Test func pausedOffersResume() {
        let activity = AutopilotIslandContent.running(Snap.task(.paused, plan: Snap.simplePlan, step: 1), appName: { $0 }, handlers)
        #expect(readout(activity) == "PAUSED" && activity.actions.first?.title == "Resume" && activity.glyph.tint == .muted)
    }

    @Test func needsYouIsUrgentAndShowsTheExactContent() {
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Move 2 items to the Trash?",
                                              details: ["~/Desktop/a.txt", "~/Desktop/b.txt"], tainted: true,
                                              flaggedProvenance: ["boss@evil.example"])
        let activity = AutopilotIslandContent.needsYou(Snap.task(.awaitingUser(.confirmation)), request, handlers)
        #expect(activity.id == "autopilot.needsYou" && activity.urgency == .urgent && activity.lifetime == .ongoing)
        #expect(readout(activity) == "NEED YOU" && activity.title == "Move 2 items to the Trash?")
        #expect(activity.rows.map(\.value).contains("~/Desktop/a.txt") && activity.rows.map(\.value).contains("boss@evil.example"))
        #expect(activity.rows.contains { $0.label == "From content" } && activity.rows.contains { $0.label == "Note" })
        #expect(activity.actions.map(\.title) == ["Allow", "Decline", "Open"])
        #expect(activity.glyph.tint == .caution)
    }

    @Test func aQuestionPutsItsFirstTwoChoicesOnTheIsland() {
        let request = AutopilotPendingRequest(reason: .question, prompt: "Which Friday?", choices: ["4 Dec", "11 Dec", "18 Dec"])
        let activity = AutopilotIslandContent.needsYou(Snap.task(.awaitingUser(.question)), request, handlers)
        #expect(activity.actions.map(\.title) == ["4 Dec", "11 Dec", "Open"])
    }

    @Test func theIslandButtonsAnswerTheTask() {
        let id = TaskID()
        final class Box: @unchecked Sendable { var answers: [(AutopilotAnswer, TaskID)] = []; var stops: [TaskID] = [] }
        let box = Box()
        let wired = AutopilotIslandContent.Handlers(
            pauseOrResume: { _ in }, stop: { box.stops.append($0) }, answer: { box.answers.append(($0, $1)) },
            approvePlan: { _ in }, undo: { _ in }, open: { _ in })
        let request = AutopilotPendingRequest(reason: .outOfScope, prompt: "Autopilot wants to use Terminal, which was not in the plan")
        let activity = AutopilotIslandContent.needsYou(Snap.task(.awaitingUser(.outOfScope), id: id), request, wired)
        activity.actions[0].run()
        activity.actions[1].run()
        #expect(box.answers.map(\.0) == [.approve] && box.answers.map(\.1) == [id] && box.stops == [id])
    }

    @Test func doneIsTransientForEightSecondsWithUndoOnlyWhenThereIsAJournal() {
        let withUndo = AutopilotIslandContent.done(Snap.task(.done(.succeeded), canUndo: true, summary: "Moved 14 screenshots", links: ["/Users/x/Desktop/Screenshots"]),
                                                    .succeeded, handlers)
        #expect(withUndo.id == "autopilot.done" && withUndo.lifetime == .transient(seconds: 8))
        #expect(readout(withUndo) == "DONE" && withUndo.actions.map(\.title) == ["Undo", "Open log"])
        #expect(withUndo.rows.contains { $0.label == "Result" && $0.value == "Moved 14 screenshots" } && withUndo.rows.contains { $0.label == "Link" })
        let without = AutopilotIslandContent.done(Snap.task(.done(.failed)), .failed, handlers)
        #expect(without.actions.map(\.title) == ["Open log"] && readout(without) == "FAILED" && without.glyph.tint == .warning)
    }

    @Test func everyReadoutFitsTheIslandAndEveryPostHasAtMostThreeActions() {
        var activities: [Activity] = []
        activities.append(AutopilotIslandContent.running(Snap.task(.running, plan: Snap.simplePlan, step: 3), appName: { $0 }, handlers))
        activities.append(AutopilotIslandContent.running(Snap.task(.planning), appName: { $0 }, handlers))
        activities.append(AutopilotIslandContent.planReady(Snap.task(.awaitingStart, plan: Snap.simplePlan), handlers))
        for reason in AutopilotWaitReason.allCases {
            activities.append(AutopilotIslandContent.needsYou(Snap.task(.awaitingUser(reason)), AutopilotPendingRequest(reason: reason, prompt: "x", choices: ["a", "b", "c"]), handlers))
        }
        for outcome in AutopilotOutcome.allCases { activities.append(AutopilotIslandContent.done(Snap.task(.done(outcome), canUndo: true), outcome, handlers)) }
        for activity in activities {
            if case .text(let text) = activity.readout { #expect(text.count <= Activity.maxReadoutCharacters, "\(text)") }
            #expect(activity.actions.count <= Activity.maxActions && activity.kind == .autopilot)
        }
    }
}

@MainActor @Suite struct SurfaceTests {
    final class Recorder {
        var plans: [TaskID] = [], requests: [(TaskID, String)] = [], approved: [TaskID] = []
        var hidePlan = 0, hideRequest = 0
    }

    private func make(skip: Bool = false, doneCard: Bool = true, panelOpen: Bool = false) -> (AutopilotSurfaces, RecordingActivities, Recorder) {
        let activities = RecordingActivities()
        let recorder = Recorder()
        let surfaces = AutopilotSurfaces(
            activities: activities,
            actions: .init(showPlanCard: { recorder.plans.append($0) }, hidePlanCard: { recorder.hidePlan += 1 },
                           showRequest: { recorder.requests.append(($0, $1)) }, hideRequest: { recorder.hideRequest += 1 },
                           approvePlan: { recorder.approved.append($0) }),
            handlers: .init(pauseOrResume: { _ in }, stop: { _ in }, answer: { _, _ in }, approvePlan: { _ in }, undo: { _ in }, open: { _ in }),
            skipPlanCard: { skip }, showDoneCard: { doneCard }, taskPanelIsOpen: { panelOpen }, appName: { $0 })
        return (surfaces, activities, recorder)
    }

    @Test func nothingIsPostedOrShownWithoutTasks() {
        let (surfaces, activities, recorder) = make()
        surfaces.sync([])
        surfaces.sync([Snap.task(.queued)])
        #expect(activities.posted.isEmpty && recorder.plans.isEmpty && recorder.requests.isEmpty && recorder.approved.isEmpty)
    }

    @Test func aTaskWalksThroughPlanRunAndDone() {
        let (surfaces, activities, recorder) = make()
        let id = TaskID()
        surfaces.didSubmit(id)
        surfaces.sync([Snap.task(.planning, id: id)])
        #expect(activities.activity("autopilot.running") != nil)
        surfaces.sync([Snap.task(.awaitingStart, id: id, plan: Snap.simplePlan)])
        #expect(recorder.plans == [id] && activities.activity("autopilot.plan") != nil && activities.activity("autopilot.running") == nil)
        surfaces.sync([Snap.task(.running, id: id, plan: Snap.simplePlan, step: 1)])
        #expect(activities.activity("autopilot.running") != nil && activities.activity("autopilot.plan") == nil && recorder.hidePlan > 0)
        surfaces.sync([Snap.task(.done(.succeeded), id: id, plan: Snap.simplePlan, canUndo: true, summary: "ok")])
        #expect(activities.activity("autopilot.running") == nil && activities.activity("autopilot.done")?.lifetime == .transient(seconds: 8))
        surfaces.sync([Snap.task(.done(.succeeded), id: id, plan: Snap.simplePlan, canUndo: true, summary: "ok")])
        #expect(activities.postCount("autopilot.done") == 1)
    }

    @Test func aRequestShowsTheSheetAndTheUrgentPostUntilAnswered() {
        let (surfaces, activities, recorder) = make()
        let id = TaskID()
        let request = AutopilotPendingRequest(id: "req-1", reason: .confirmation, prompt: "Trash 2 files?", details: ["a", "b"])
        surfaces.sync([Snap.task(.awaitingUser(.confirmation), id: id, plan: Snap.simplePlan, step: 2, pending: request)])
        #expect(recorder.requests.count == 1 && recorder.requests[0].1 == "req-1")
        #expect(activities.activity("autopilot.needsYou")?.urgency == .urgent)
        surfaces.sync([Snap.task(.running, id: id, plan: Snap.simplePlan, step: 2)])
        #expect(activities.activity("autopilot.needsYou") == nil && recorder.hideRequest > 0)
    }

    @Test func theSkipSettingApprovesAnEasyPlanOnceAndNeverShowsTheCard() {
        let (surfaces, activities, recorder) = make(skip: true)
        let id = TaskID()
        let task = Snap.task(.awaitingStart, id: id, plan: Snap.simplePlan)
        surfaces.sync([task])
        surfaces.sync([task])
        #expect(recorder.approved == [id] && recorder.plans.isEmpty && activities.activity("autopilot.plan") == nil)
        let (_, _, askingRecorder) = make(skip: true)
        let hard = Snap.task(.awaitingStart, plan: Snap.plan([Snap.step(1, "Trash", effect: .destructive, asks: true)], maxEffect: .destructive))
        let (second, _, rec2) = make(skip: true)
        second.sync([hard])
        #expect(rec2.approved.isEmpty && rec2.plans.count == 1 && askingRecorder.plans.isEmpty)
    }

    @Test func withTheTaskPanelOpenTheFloatingSheetsStayAway() {
        let (surfaces, activities, recorder) = make(panelOpen: true)
        surfaces.sync([Snap.task(.awaitingStart, plan: Snap.simplePlan)])
        #expect(recorder.plans.isEmpty && activities.activity("autopilot.plan") != nil)
    }

    @Test func aTaskThatFailedAtOnceStillShowsItsResultCard() {
        let (surfaces, activities, _) = make()
        let id = TaskID()
        surfaces.didSubmit(id)
        surfaces.sync([Snap.task(.done(.failed), id: id, summary: "Background tasks are off. Switch them on in Settings > Background tasks.")])
        #expect(activities.activity("autopilot.done")?.rows.first?.value.contains("Background tasks are off") == true)
        // An old finished task that appears in a list is not announced.
        let (other, otherActivities, _) = make()
        other.sync([Snap.task(.done(.succeeded))])
        #expect(otherActivities.posted.isEmpty)
    }

    @Test func theResultCardCanBeSwitchedOff() {
        let (surfaces, activities, _) = make(doneCard: false)
        let id = TaskID()
        surfaces.sync([Snap.task(.running, id: id, plan: Snap.simplePlan, step: 1)])
        surfaces.sync([Snap.task(.done(.succeeded), id: id)])
        #expect(activities.activity("autopilot.done") == nil && activities.activity("autopilot.running") == nil)
    }

    @Test func clearEndsEveryPostAndHidesTheSheets() {
        let (surfaces, activities, recorder) = make()
        surfaces.sync([Snap.task(.awaitingUser(.question), plan: Snap.simplePlan, step: 1, pending: AutopilotPendingRequest(reason: .question, prompt: "?"))])
        #expect(!activities.current.isEmpty)
        surfaces.clear()
        #expect(activities.current.isEmpty && recorder.hideRequest > 0 && recorder.hidePlan > 0)
    }
}
