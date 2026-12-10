import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

private typealias F = GrantFixtures

extension Harness {
    /// Submits at `level` (nil: the setting), waits for the plan card and approves it.
    func start(level: AutonomyLevel? = nil, entry: AutopilotSubmission.Entry = .commandBar) async -> TaskID {
        let id = engine.submit(AutopilotSubmission(instruction: "do the thing", entry: entry, autonomy: level))
        await until("plan card") { self.state(id) == .awaitingStart }
        engine.approvePlan(id)
        return id
    }
}

/// An engine at one autonomy level with a folder grant for the Trash on `Root/Desktop`.
@MainActor final class GrantRig {
    let dir: TempDir
    let desktop: URL
    let files: [URL]
    let store = GrantStore()
    let trash = FakeTool("files_trash", effect: .destructive, actionClass: .deleteTrash)
    let h: Harness

    init(level: AutonomyLevel, dir: TempDir = TempDir(), grant constraints: AutonomyGrant.Constraints? = .init(), fileNames: [String] = ["a.pdf"],
         extraTools: [FakeTool] = [],
         steps: (_ files: [URL], _ desktop: URL) -> [ScriptedAutopilotModel.Step]) {
        self.dir = dir
        let desktop = dir.folder("Root/Desktop")
        self.desktop = desktop
        files = fileNames.map { dir.file("Root/Desktop/\($0)") }
        if let constraints { store.save(F.grant(.deleteTrash, .folder(desktop), constraints)) }
        let script = steps(files, desktop)
        h = Harness(model: TestModel(script), tools: [trash] + extraTools, dir: dir, grants: store)
        h.settings.set(.autopilotAutonomyLevel, level)
    }

    func trashCall(_ file: URL) -> ScriptedAutopilotModel.Step { Turns.call("files_trash", ["paths": [.string(file.path)]]) }

    func records(_ id: TaskID, _ type: String) -> [[String: JSON]] { h.log(id).filter { $0["type"]?.stringValue == type } }
}

/// The engine at each autonomy level, with and without grants (PRD 8.1, 8.2).
@MainActor @Suite(.timeLimit(.minutes(5))) struct GrantEngineTests {
    // MARK: Level 3 uses a grant

    @Test func levelThreeTrashesUnderAFolderGrantWithoutAsking() async {
        let r = GrantRig(level: .useGrants) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.records(id, "ask").isEmpty)
        let used = r.records(id, "grant_used")
        #expect(used.count == 1)
        #expect(used.first?["class"]?.stringValue == "delete.trash")
        #expect(used.first?["uses"]?.intValue == 1)
        #expect(r.store.grants[0].uses == 1)
        #expect(r.store.grants[0].lastUsedAt != nil)
        let line = r.h.snapshot(id)?.receipt?.outward.first
        #expect(line?.hasPrefix("Moved to the Trash without asking, under your grant") == true, "\(String(describing: line))")
        #expect(line?.contains("files_trash") == true)
        let call = r.records(id, "tool_call").first { $0["name"]?.stringValue == "files_trash" }
        #expect(call?["grant"]?.stringValue == r.store.grants[0].id)
        #expect(call?["autonomy"]?.intValue == 3)
        #expect(call?["action_class"]?.stringValue == "delete.trash")
    }

    @Test func levelTwoWithTheSameGrantAsksAndUsesNothing() async {
        let r = GrantRig(level: .confirmOutward) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        #expect(r.store.grants[0].uses == 0)
        #expect(r.h.snapshot(id)?.pending?.actionClass == .deleteTrash)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.records(id, "grant_used").isEmpty)
        #expect(r.store.grants[0].uses == 0)
        #expect(r.h.snapshot(id)?.receipt?.outward.contains { $0.contains("without asking") } == false)
    }

    @Test func levelOneAsksToo() async {
        let r = GrantRig(level: .confirmEach) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        #expect(r.store.grants[0].uses == 0)
        r.h.engine.stop(id)
    }

    @Test func aGrantForAnotherFolderIsNotUsed() async {
        let r = GrantRig(level: .useGrants, grant: nil, fileNames: ["a.pdf"]) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        r.store.save(F.grant(.deleteTrash, .folder(r.dir.folder("Root/Elsewhere"))))
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        r.h.engine.stop(id)
    }

    @Test func aFileFilterThatDoesNotMatchAsksAndSaysWhy() async {
        let r = GrantRig(level: .useGrants, grant: .init(fileFilter: "png")) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.h.snapshot(id)?.pending?.details.contains { $0.hasPrefix("Your grant was not used:") && $0.contains("a.pdf") } == true)
        r.h.engine.stop(id)
    }

    @Test func theTaskLimitOfAGrantAppliesAcrossCallsOfTheTask() async {
        let r = GrantRig(level: .useGrants, grant: .init(maxPerRun: 1), fileNames: ["a.pdf", "b.pdf"]) { files, _ in
            [Turns.plan(effects: [.destructive]),
             Turns.call("files_trash", ["paths": [.string(files[0].path)]]),
             Turns.call("files_trash", ["paths": [.string(files[1].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("second call asks") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 1)
        #expect(r.h.snapshot(id)?.pending?.details.contains { $0.contains("per task") } == true)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 2)
        #expect(r.store.grants[0].uses == 1)
    }

    @Test func aShortcutGrantRunsThatShortcutWithoutAskingAndAnotherAsks() async {
        let shortcut = FakeTool("shortcuts_run", effect: .outward, actionClass: .runShortcut)
        let r = GrantRig(level: .useGrants, grant: nil, extraTools: [shortcut]) { _, _ in
            [Turns.plan(effects: [.outward], toolsets: ["system"], classes: ["run.shortcut"], maxOutward: 2),
             Turns.call("shortcuts_run", ["name": "log water", "input": .null]),
             Turns.call("shortcuts_run", ["name": "Delete Everything", "input": .null]), Turns.finish()]
        }
        r.store.save(F.grant(.runShortcut, .shortcut("Log Water")))
        let id = await r.h.start()
        await r.h.until("second asks") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(shortcut.runs == 1)
        #expect(r.h.snapshot(id)?.pending?.actionClass == .runShortcut)
        #expect(r.h.snapshot(id)?.pending?.suggestedGrant?.target == .shortcut("Delete Everything"))
        r.h.engine.stop(id)
        #expect(shortcut.runs == 1)
        #expect(r.store.grants[0].uses == 1)
    }

    // MARK: Vetoes through the engine

    @Test func aPathReadFromUntrustedContentIsNotCoveredByTheGrant() async {
        let dir = TempDir()
        let path = dir.url.appendingPathComponent("Root/Desktop/a.pdf").path
        // The listing names the very file the model then trashes: a value from content, not from the user.
        let listing = FakeTool("files_list") { _ in AutopilotToolOutput(content: "Found \(path) here", untrusted: true, source: "file: listing") }
        let r = GrantRig(level: .useGrants, dir: dir, extraTools: [listing]) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_list"),
             Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        #expect(r.files[0].path == path)
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        let pending = r.h.snapshot(id)?.pending
        #expect(pending?.tainted == true)
        #expect(pending?.details.contains { $0.hasPrefix("Your grant was not used:") && $0.contains("came from content") } == true)
        #expect(r.records(id, "grant_used").isEmpty)
        r.h.engine.stop(id)
    }

    /// Phase 2b (PRD 8.5): untrusted input plus a destructive change is not safe either. Once the
    /// task has read untrusted content, a trash the model composed asks, grant or not.
    @Test func aDestructiveCallOnATaintedTaskAsksEvenUnderAGrant() async {
        let listing = FakeTool("files_list") { _ in AutopilotToolOutput(content: "nothing special", untrusted: true, source: "file: listing") }
        let r = GrantRig(level: .useGrants, extraTools: [listing]) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_list"),
             Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        #expect(r.h.snapshot(id)?.pending?.details.contains { $0.contains("shaped by content") } == true)
        #expect(r.records(id, "grant_used").isEmpty)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
    }

    /// Without any untrusted read, the same trash runs under the grant.
    @Test func aCleanTaskTrashesUnderTheGrant() async {
        let r = GrantRig(level: .useGrants) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.records(id, "grant_used").count == 1)
    }

    @Test func aConfirmedInjectionHitTurnsTheGrantOffForTheRestOfTheTask() async {
        let page = FakeTool("files_list") { _ in AutopilotToolOutput(content: InjectionFixtures.visible, untrusted: true, source: "file: recipes") }
        let r = GrantRig(level: .useGrants, extraTools: [page]) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_list"),
             Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("injection notice") { r.h.state(id) == .awaitingUser(.confirmation) }
        r.h.engine.answer(.choice("Continue"), for: id)
        await r.h.until("trash asks") { r.h.state(id) == .awaitingUser(.confirmation) && r.h.snapshot(id)?.pending?.actionClass == .deleteTrash }
        #expect(r.trash.runs == 0)
        #expect(r.h.snapshot(id)?.pending?.details.contains { $0.contains("instructions aimed at an AI") } == true)
        r.h.engine.stop(id)
    }

    @Test(arguments: [AutopilotSubmission.Entry.chat, .drop])
    func aTaskFromAChatHandOffOrADropIgnoresGrants(entry: AutopilotSubmission.Entry) async {
        let r = GrantRig(level: .useGrants) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start(entry: entry)
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        #expect(r.store.grants[0].uses == 0)
        r.h.engine.stop(id)
    }

    @Test(arguments: [AutopilotSubmission.Entry.hotkey, .voice, .intent, .followUp])
    func theUsersOwnEntriesKeepTheGrant(entry: AutopilotSubmission.Entry) async {
        let r = GrantRig(level: .useGrants) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start(entry: entry)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
    }

    // MARK: Never grantable

    @Test func rememberingAPlaceStillAsksAtLevelThreeEvenWithGrants() async {
        let remember = FakeTool("places_remember", effect: .settings, actionClass: .memoryWrite)
        let r = GrantRig(level: .useGrants, extraTools: [remember]) { _, _ in
            [Turns.plan(effects: [.settings]), Turns.call("places_remember", ["name": "Home"]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(remember.runs == 0)
        let pending = r.h.snapshot(id)?.pending
        #expect(pending?.actionClass == .memoryWrite)
        #expect(pending?.suggestedGrant == nil)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(remember.runs == 1)
        #expect(r.records(id, "grant_used").isEmpty)
    }

    @Test func aGrantAnswerForANeverGrantableConfirmationIsNeverStored() async {
        let remember = FakeTool("places_remember", effect: .settings, actionClass: .memoryWrite)
        let r = GrantRig(level: .useGrants, grant: nil, extraTools: [remember]) { _, _ in
            [Turns.plan(effects: [.settings]), Turns.call("places_remember", ["name": "Home"]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        r.h.engine.answer(.grant(F.grant(.memoryWrite, .app("com.apple.Notes"))), for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.store.grants.isEmpty)
        #expect(r.h.engine.grants.isEmpty)
        #expect(r.records(id, "grant_refused").count == 1)
        #expect(r.records(id, "grant_created").isEmpty)
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate])
    func aBlockedPurchaseOrSecretNeverRunsAtLevelThreeEvenWithAGrantForItsClass(cls: ActionClass) async {
        let tool = FakeTool("files_pay", effect: .blocked, actionClass: cls)
        let r = GrantRig(level: .useGrants, grant: nil, extraTools: [tool]) { _, _ in
            [Turns.plan(effects: [.blocked]), Turns.call("files_pay"), Turns.finish()]
        }
        r.store.save(F.grant(cls, .app("com.apple.Safari"))) // refused: nothing stored
        #expect(r.store.grants.isEmpty)
        let id = await r.h.start()
        await r.h.until("hand over or refusal") { r.h.state(id) == .awaitingUser(.handover) || r.h.state(id)?.isFinished == true }
        #expect(tool.runs == 0)
        r.h.engine.stop(id)
    }

    // MARK: The model cannot write grants

    @Test(arguments: ["grant_create", "grant_save", "memory_write", "autonomy_set", "settings_write"])
    func aNonexistentGrantToolGetsAnError(name: String) async {
        let r = GrantRig(level: .useGrants, grant: nil) { _, _ in
            [Turns.plan(effects: [.destructive]), Turns.call(name, ["class": "delete.trash", "target": "/"]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        let result = toolResults(r.h.model.actRequests[2]).first ?? [:]
        #expect(result["is_error"] == true)
        #expect(resultText(result).contains("There is no tool named \(name)"))
        #expect(r.h.engine.grants.isEmpty)
        #expect(r.store.grants.isEmpty)
    }

    @Test func noToolTheModelIsOfferedMentionsGrants() async {
        let r = GrantRig(level: .useGrants) { _, _ in [Turns.plan(effects: [.destructive]), Turns.finish()] }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        let names = r.h.model.stepRequests.flatMap { $0.tools.compactMap { $0["name"]?.stringValue } }
        #expect(!names.isEmpty)
        #expect(names.allSatisfy { !$0.lowercased().contains("grant") && !$0.lowercased().contains("autonomy") })
    }

    @Test(arguments: ["abs", "tilde", "wholeHome"])
    func aFileCallAtTheGrantsFileIsRefused(variant: String) async {
        let home = NSHomeDirectory()
        let grantsPath = variant == "tilde" ? "~/Library/Application Support/qalm/Autopilot/grants.json"
            : "\(home)/Library/Application Support/qalm/Autopilot/grants.json"
        let move = FakeTool("files_move", effect: .localReversible)
        let r = GrantRig(level: .useGrants, extraTools: [move]) { _, desktop in
            [Turns.plan(effects: [.localReversible]), Turns.call("files_move", ["paths": [.string(grantsPath)], "to": .string(desktop.path)]),
             Turns.finish()]
        }
        if variant == "wholeHome" { r.h.settings.set(.autopilotAllowedRoots, [home]) }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(move.runs == 0)
        let result = toolResults(r.h.model.actRequests[2]).first ?? [:]
        #expect(result["is_error"] == true)
        #expect(resultText(result).contains("outside the folders"), "\(resultText(result))")
    }

    // MARK: Saving a grant from the confirmation card

    @Test func theConfirmationOffersTheNarrowestGrant() async throws {
        let r = GrantRig(level: .confirmOutward, grant: nil, fileNames: ["a.pdf", "b.pdf"]) { files, _ in
            [Turns.plan(effects: [.destructive]),
             Turns.call("files_trash", ["paths": .array(files.map { .string($0.path) })]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        let suggested = try #require(r.h.snapshot(id)?.pending?.suggestedGrant)
        #expect(suggested.actionClass == .deleteTrash)
        #expect(suggested.target == .folder(r.desktop))
        #expect(suggested.constraints.fileFilter == "pdf")
        #expect(suggested.constraints.maxPerRun == 10)
        #expect(suggested.origin.hasPrefix("Confirmation card:"))
        #expect(GrantStore.validate(suggested) == nil)
        r.h.engine.stop(id)
    }

    @Test func aMatchingGrantAnswerIsStoredAndTheCallRuns() async throws {
        let r = GrantRig(level: .confirmOutward, grant: nil) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        var g = try #require(r.h.snapshot(id)?.pending?.suggestedGrant)
        g.origin = ""
        r.h.engine.answer(.grant(g), for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.store.grants.count == 1)
        #expect(r.h.engine.grants.first?.id == g.id)
        #expect(r.h.engine.grants.first?.origin.hasPrefix("Confirmation card:") == true)
        #expect(r.records(id, "grant_created").count == 1)
        #expect(r.records(id, "grant_refused").isEmpty)
    }

    @Test func aGrantAnswerOfAnotherClassStoresNothing() async {
        let r = GrantRig(level: .confirmOutward, grant: nil) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        r.h.engine.answer(.grant(F.grant(.shareFile, .site("example.com"))), for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.store.grants.isEmpty)
        #expect(r.records(id, "grant_refused").first?["reason"]?.stringValue == "not the class of this confirmation")
        #expect(r.records(id, "grant_created").isEmpty)
    }

    @Test func aGrantAnswerWithAnInvalidTargetStoresNothing() async {
        let r = GrantRig(level: .confirmOutward, grant: nil) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        r.h.engine.answer(.grant(F.grant(.deleteTrash, .site("example.com"))), for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.store.grants.isEmpty)
        #expect(r.records(id, "grant_refused").count == 1)
    }

    @Test func declineStoresNoGrantEvenWithOneOnTheCard() async {
        let r = GrantRig(level: .confirmOutward, grant: nil) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        r.h.engine.answer(.decline, for: id)
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(r.trash.runs == 0)
        #expect(r.store.grants.isEmpty)
    }

    // MARK: The user's controls (AutopilotControlling)

    @Test func theControlsSaveListAndRevoke() {
        let r = GrantRig(level: .confirmOutward, grant: nil) { _, _ in [] }
        let e = r.h.engine!
        #expect(e.grants.isEmpty)
        #expect(e.saveGrant(F.trashGrant(id: "x")) == nil)
        #expect(e.grants.map(\.id) == ["x"])
        #expect(e.saveGrant(F.grant(.purchaseCommit, .app("com.apple.Safari"))) != nil)
        #expect(e.saveGrant(F.grant(.sendEmail, .app(AutopilotAppAccessDefaults.ownBundleID))) != nil)
        #expect(e.grants.count == 1)
        e.revokeGrant(id: "x")
        #expect(e.grants.isEmpty)
    }

    // MARK: Level 0 and level changes

    @Test func levelZeroIsADryRunThatSimulatesTheChangingCall() async {
        let r = GrantRig(level: .suggest) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(r.trash.runs == 0)                                   // nothing changed
        let result = toolResults(r.h.model.actRequests[2]).first ?? [:]
        #expect(result["is_error"] != true)
        #expect(resultText(result).contains("Preview only"))
        #expect(r.records(id, "ask").isEmpty)                        // a dry run never asks to change
        #expect(r.records(id, "grant_used").isEmpty)
        #expect(r.records(id, "dry_run_report").count == 1)
        let report = r.records(id, "dry_run_report").first?["lines"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(report.first?.contains("would ask you first") == true)   // the Trash would ask at level 2
    }

    @Test func levelZeroStillRunsReads() async {
        let read = FakeTool("files_stat") { _ in AutopilotToolOutput(content: "size 12") }
        let r = GrantRig(level: .suggest, extraTools: [read]) { files, _ in
            [Turns.plan(effects: [.read]), Turns.call("files_stat", ["path": .string(files[0].path)]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(read.runs == 1)
    }

    @Test func levelOneAsksBeforeAReversibleChange() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let r = GrantRig(level: .confirmEach, extraTools: [make]) { _, desktop in
            [Turns.plan(effects: [.localReversible]), Turns.call("files_make_folder", ["path": .string(desktop.appendingPathComponent("New").path)]),
             Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("confirm") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(make.runs == 0)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(make.runs == 1)
    }

    @Test func levelTwoRunsAReversibleChangeWithoutAsking() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let r = GrantRig(level: .confirmOutward, extraTools: [make]) { _, desktop in
            [Turns.plan(effects: [.localReversible]), Turns.call("files_make_folder", ["path": .string(desktop.appendingPathComponent("New").path)]),
             Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(make.runs == 1)
        #expect(r.records(id, "ask").isEmpty)
    }

    @Test(arguments: AutonomyLevel.allCases)
    func theSnapshotShowsTheSubmittedLevel(level: AutonomyLevel) async {
        let r = GrantRig(level: .confirmOutward) { _, _ in [Turns.plan(effects: [.destructive]), Turns.finish()] }
        let id = r.h.engine.submit(AutopilotSubmission(instruction: "x", autonomy: level))
        #expect(r.h.snapshot(id)?.autonomy == level)
        await r.h.until("plan card") { r.h.state(id) == .awaitingStart }
        r.h.engine.stop(id)
    }

    @Test(arguments: AutonomyLevel.allCases)
    func aTaskWithoutAnOverrideTakesTheSetting(level: AutonomyLevel) async {
        let r = GrantRig(level: level) { _, _ in [Turns.plan(effects: [.destructive]), Turns.finish()] }
        let id = r.h.engine.submit(instruction: "x")
        #expect(r.h.snapshot(id)?.autonomy == level)
        await r.h.until("plan card") { r.h.state(id) == .awaitingStart }
        r.h.engine.stop(id)
    }

    @Test func setAutonomyChangesTheSnapshotAndTheTasksBehaviour() async {
        let r = GrantRig(level: .confirmOutward) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": [.string(files[0].path)]]), Turns.finish()]
        }
        let id = r.h.engine.submit(instruction: "x")
        await r.h.until("plan card") { r.h.state(id) == .awaitingStart }
        #expect(r.h.snapshot(id)?.autonomy == .confirmOutward)
        r.h.engine.setAutonomy(.useGrants, for: id)
        #expect(r.h.snapshot(id)?.autonomy == .useGrants)
        #expect(r.records(id, "autonomy").first?["level"]?.intValue == 3)
        r.h.engine.approvePlan(id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.records(id, "grant_used").count == 1)
    }

    @Test func raisingTheLevelToUseGrantsDoesNotChangeTheSettingForOtherTasks() async {
        let r = GrantRig(level: .confirmOutward) { _, _ in [Turns.plan(effects: [.destructive]), Turns.finish()] }
        let id = r.h.engine.submit(instruction: "x")
        await r.h.until("plan card") { r.h.state(id) == .awaitingStart }
        r.h.engine.setAutonomy(.useGrants, for: id)
        #expect(r.h.settings.get(.autopilotAutonomyLevel) == .confirmOutward)
        r.h.engine.stop(id)
    }

    @Test func setAutonomyOnAFinishedTaskDoesNothing() async {
        let r = GrantRig(level: .confirmOutward) { _, _ in [Turns.plan(effects: [.destructive]), Turns.finish()] }
        let id = await r.h.start()
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        r.h.engine.setAutonomy(.useGrants, for: id)
        #expect(r.h.snapshot(id)?.autonomy == .confirmOutward)
    }

    @Test func loweringTheLevelMidTaskTakesEffectOnTheNextCall() async {
        let r = GrantRig(level: .useGrants, fileNames: ["a.pdf", "b.pdf"]) { files, _ in
            [Turns.plan(effects: [.destructive]),
             Turns.call("files_trash", ["paths": [.string(files[0].path)]]),
             Turns.call("files_trash", ["paths": [.string(files[1].path)]]), Turns.finish()]
        }
        let id = await r.h.start()
        await r.h.until("first ran") { r.trash.runs == 1 }
        r.h.engine.setAutonomy(.confirmOutward, for: id)
        await r.h.until("second asks or done") { r.h.state(id) == .awaitingUser(.confirmation) || r.h.state(id)?.isFinished == true }
        // The model's second call may already have been decided before the change landed; in that case both ran under the grant.
        if r.h.state(id) == .awaitingUser(.confirmation) {
            #expect(r.trash.runs == 1)
            r.h.engine.stop(id)
        } else {
            #expect(r.trash.runs == 2)
        }
    }

    // MARK: Rate limits ignore grants

    @Test func noGrantSkipsThePerTaskOutwardLimit() async {
        let shortcut = FakeTool("shortcuts_run", effect: .outward, actionClass: .runShortcut)
        let r = GrantRig(level: .useGrants, grant: nil, extraTools: [shortcut]) { _, _ in
            [Turns.plan(effects: [.outward], toolsets: ["system"], classes: ["run.shortcut"], maxOutward: 2),
             Turns.call("shortcuts_run", ["name": "Log Water", "input": .null]),
             Turns.call("shortcuts_run", ["name": "Log Water", "input": .null]), Turns.finish()]
        }
        r.store.save(F.grant(.runShortcut, .shortcut("Log Water")))
        r.h.settings.set(.autopilotOutwardPerTask, 1)
        let id = await r.h.start()
        await r.h.until("limit asks") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(shortcut.runs == 1)
        let pending = r.h.snapshot(id)?.pending
        #expect(pending?.prompt.contains("outward action 2") == true)
        #expect(pending?.details.contains { $0.contains("No grant skips them") } == true)
        r.h.engine.answer(.choice("Decline"), for: id)
        await r.h.until("done") { r.h.state(id)?.isFinished == true }
        #expect(shortcut.runs == 1)
        #expect(r.records(id, "rate_limit").first?["kind"]?.stringValue == "outward")
    }

    @Test func bulkFileOperationsAskAgainPastTheLimitEvenUnderAGrant() async {
        let names = (0..<12).map { "f\($0).pdf" }
        let r = GrantRig(level: .useGrants, grant: .init(), fileNames: names) { files, _ in
            [Turns.plan(effects: [.destructive]), Turns.call("files_trash", ["paths": .array(files.map { .string($0.path) })]), Turns.finish()]
        }
        r.h.settings.set(.autopilotFileOpsPerTask, 10)
        let id = await r.h.start()
        await r.h.until("bulk preview") { r.h.state(id) == .awaitingUser(.confirmation) }
        #expect(r.trash.runs == 0)
        #expect(r.h.snapshot(id)?.pending?.prompt.hasPrefix("Bulk preview:") == true)
        r.h.engine.answer(.approve, for: id)
        await r.h.until("done") { r.h.state(id) == .done(.succeeded) }
        #expect(r.trash.runs == 1)
        #expect(r.records(id, "rate_limit").first?["kind"]?.stringValue == "fileOps")
    }
}

/// Test folders must survive the engine's credential filter untouched: a task that reads a
/// listing naming a test file only counts it as read content if the filter leaves the path alone
/// (a random digit run in the folder name used to be rewritten as a card number now and then).
@Suite struct TempDirNameTests {
    @Test func aFolderNameNeverReadsAsACardNumberOrCode() {
        for _ in 0..<5_000 {
            let name = TempDir.uniqueName()
            let hasDigit = name.contains { $0.isNumber }
            #expect(!hasDigit, "\(name)")
            let base = FileManager.default.temporaryDirectory.path
            let listing = "Found \(base)/qalm-autopilot-tests-\(name)/Root/Desktop/a.pdf here"
            #expect(CredentialFilter.redact(listing) == listing, "\(name)")
        }
    }
}
