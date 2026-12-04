import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// Plan as data (PRD 4.3 "Plan"): the schema, the parser and the engine's validation.
@Suite struct PlanSchemaTests {
    /// The PRD 4.3 example, verbatim in shape.
    static let example = """
    { "clarifications": [],
      "assumptions": ["'Friday' is 4 December 2026"],
      "steps": [
        { "id": 1, "title": "Find the last email from Prof. Lindqvist", "surface": "native", "app": "com.apple.mail",
          "toolset": "mail", "effect": "read", "actionClass": "read.local", "dependsOn": [],
          "produces": ["thread"], "postcondition": { "kind": "blackboardHas", "key": "thread" } },
        { "id": 2, "title": "Draft a reply saying I'll submit by Monday", "surface": "native", "app": "com.apple.mail",
          "toolset": "mail", "effect": "localReversible", "actionClass": "write.local", "dependsOn": [1], "produces": [],
          "postcondition": { "kind": "mailDraftExists", "inReplyTo": "$thread.id", "recipients": "$thread.sender" } } ],
      "commitments": { "actionClasses": ["read.local", "write.local"], "recipients": [], "sites": [],
                       "folders": [], "maxOutward": 0, "spend": "none" },
      "budget": { "profile": "quick" } }
    """

    @Test func thePRDExampleParses() throws {
        let draft = try PlanParser.parse(Self.example).get()
        #expect(draft.assumptions == ["'Friday' is 4 December 2026"])
        #expect(draft.steps.count == 2)
        #expect(draft.steps[0].toolset == "mail" && draft.steps[0].produces == ["thread"])
        #expect(draft.steps[0].postcondition == .blackboardHas(key: "thread"))
        #expect(draft.steps[1].dependsOn == [1] && draft.steps[1].effect == .localReversible)
        #expect(draft.steps[1].postcondition == .mailDraftExists(recipients: ["$thread.sender"], subjectContains: nil, bodyHash: nil))
        #expect(draft.commitments.actionClasses == ["read.local", "write.local"])
        #expect(draft.budgetProfile == "quick")
    }

    @Test func theSchemaIsStrictEverywhere() {
        func check(_ schema: JSON, _ path: String = "$") {
            if schema["type"]?.stringValue == "object" {
                #expect(schema["additionalProperties"] == false, "\(path) allows additional properties")
                let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                #expect(!required.isEmpty, "\(path) requires nothing")
            }
            for (key, value) in schema["properties"]?.objectValue ?? [:] { check(value, "\(path).\(key)") }
            if let items = schema["items"] { check(items, "\(path)[]") }
            for option in schema["anyOf"]?.arrayValue ?? [] { check(option, path) }
        }
        check(PlannerPrompt.schema)
        let step = PlannerPrompt.schema["properties"]?["steps"]?["items"]
        let required = Set(step?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        #expect(required == ["id", "title", "surface", "app", "toolset", "effect", "actionClass", "dependsOn", "produces", "postcondition"])
        let toolsets = step?["properties"]?["toolset"]?["enum"]?.arrayValue?.compactMap(\.stringValue)
        #expect(toolsets == Toolsets.catalogue)
    }

    @Test(arguments: [
        (#"{"kind": "fileExists"}"#, "needs path"),
        (#"{"kind": "teleported", "path": "/x"}"#, "unknown postcondition kind"),
        (#"{"kind": "all", "parts": []}"#, "needs parts"),
        (#"{"kind": "eventExists"}"#, "identifier or title"),
    ])
    func badPostconditionsAreRefused(json: String, reason: String) throws {
        let raw = try JSON.parse(json)
        guard case .failure(let failure) = PostconditionJSON.parse(raw) else {
            Issue.record("accepted \(json)")
            return
        }
        #expect(failure.text.contains(reason), "\(failure.text)")
    }

    @Test func postconditionsRoundTripThroughTheirJSON() throws {
        let conditions: [Postcondition] = [
            .fileExists(path: "~/Desktop/a.png", minSize: 10, sha256: nil), .folderContains(path: "/x", count: 3),
            .all([.fileAbsent(path: "/y"), .any([.blackboardHas(key: "k"), .judged(rubric: "looks right")])]),
            .axValue(app: "com.apple.TextEdit", selector: "node:4", equals: "Hi"), .reminderExists(identifier: nil, title: "Call"),
        ]
        for condition in conditions {
            #expect(try PostconditionJSON.parse(PostconditionJSON.json(condition)).get() == condition)
        }
    }

    @Test func blackboardReferencesResolveOrFailClosed() {
        let board: [String: JSON] = ["thread": ["id": "M1", "sender": "a@uni.edu"], "folder": "/tmp/out", "people": ["a@x", "b@x"]]
        #expect(PostconditionJSON.resolve(.fileExists(path: "$folder", minSize: nil, sha256: nil), blackboard: board)
                == .fileExists(path: "/tmp/out", minSize: nil, sha256: nil))
        #expect(PostconditionJSON.resolve(.mailDraftExists(recipients: ["$thread.sender"], subjectContains: nil, bodyHash: nil), blackboard: board)
                == .mailDraftExists(recipients: ["a@uni.edu"], subjectContains: nil, bodyHash: nil))
        #expect(PostconditionJSON.resolve(.mailDraftExists(recipients: ["$people"], subjectContains: nil, bodyHash: nil), blackboard: board)
                == .mailDraftExists(recipients: ["a@x", "b@x"], subjectContains: nil, bodyHash: nil))
        #expect(PostconditionJSON.resolve(.fileExists(path: "$missing", minSize: nil, sha256: nil), blackboard: board) == nil)
        #expect(PostconditionJSON.resolve(.noteContains(identifier: "$thread.nope", text: "x"), blackboard: board) == nil)
    }
}

@Suite struct PlanValidatorTests {
    struct Tool: AutopilotTool {
        let name: String
        let effect: ToolEffect
        var kinds: Set<String> = []
        var description: String { name }
        var inputSchema: JSON { ["type": "object"] }
        var tier: AutopilotTier { .directAPI }
        var supportedPostconditions: Set<String> { kinds }
        func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput { AutopilotToolOutput(content: "") }
    }

    let roots = [URL(fileURLWithPath: "/Users/tester/Desktop")]

    func validator(tools: [Tool] = [Tool(name: "files_list", effect: .read), Tool(name: "files_move", effect: .localReversible)],
                   vision: Bool = true, direct: Set<String> = [], lowerRung: Bool = true) -> PlanValidator {
        PlanValidator(tools: Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0 as any AutopilotTool) }), visionAvailable: vision,
                      hasDirectTools: { direct.contains($0) }, resolveApp: { $0 }, appName: { $0 }, allowedRoots: roots,
                      checkLowerRung: lowerRung)
    }

    func step(_ id: Int = 1, toolset: String = "files", surface: ToolSurface = .native, app: String? = nil,
              effect: ToolEffect = .localReversible, actionClass: ActionClass? = "move.files", dependsOn: [Int] = [],
              postcondition: Postcondition? = .folderContains(path: "/Users/tester/Desktop/S", count: 1)) -> PlanDraft.Step {
        PlanDraft.Step(id: id, title: "Step \(id)", surface: surface, app: app, toolset: toolset, effect: effect,
                       actionClass: actionClass, dependsOn: dependsOn, produces: [], postcondition: postcondition, site: nil)
    }

    func draft(_ steps: [PlanDraft.Step], folders: [String] = []) -> PlanDraft {
        PlanDraft(clarifications: [], assumptions: [], steps: steps,
                  commitments: PlanCommitments(folders: folders.map { URL(fileURLWithPath: $0) }), budgetProfile: "quick")
    }

    func rejection(_ v: PlanValidator, _ d: PlanDraft) -> PlanValidator.Rejection? {
        if case .failure(let r) = v.validate(d) { return r }
        return nil
    }

    @Test func aGoodPlanBecomesACorePlanWithScopeAndCommitments() throws {
        let d = draft([step(1, effect: .read, actionClass: "read.local", postcondition: nil), step(2, dependsOn: [1])],
                      folders: ["/Users/tester/Desktop/S"])
        let (plan, planned) = try validator().validate(d).get()
        #expect(plan.steps.map(\.id) == [1, 2])
        #expect(plan.steps[1].dependsOn == [1] && plan.steps[1].status == .pending)
        #expect(plan.scope.maxEffect == .localReversible)
        #expect(plan.scope.folders == [URL(fileURLWithPath: "/Users/tester/Desktop/S")])
        #expect(plan.commitments?.actionClasses == ["read.local", "move.files"])
        #expect(planned.map(\.toolset) == ["files", "files"])
    }

    @Test func anUnknownToolSetIsRejected() {
        #expect(rejection(validator(), draft([step(toolset: "everything")]))?.text.contains("does not exist") == true)
    }

    @Test func aChangingStepWithoutAPostconditionIsRejected() {
        #expect(rejection(validator(), draft([step(postcondition: nil)]))?.text.contains("no postcondition") == true)
    }

    @Test func anEffectBelowItsActionClassIsRejected() {
        let r = rejection(validator(), draft([step(effect: .localReversible, actionClass: "delete.trash")]))
        #expect(r?.text.contains("at least destructive") == true)
    }

    @Test func anEffectBelowEveryToolOfTheSetIsRejected() {
        let v = validator(tools: [Tool(name: "files_trash", effect: .destructive)])
        let r = rejection(v, draft([step(effect: .localReversible)]))
        #expect(r?.text.contains("every tool in files is at least destructive") == true)
    }

    @Test func dependingOnALaterStepIsRejected() {
        let r = rejection(validator(), draft([step(1, dependsOn: [2]), step(2)]))
        #expect(r?.text.contains("only on earlier steps") == true)
    }

    @Test func idsMustBeInOrder() {
        #expect(rejection(validator(), draft([step(2)]))?.text.contains("numbered in order") == true)
    }

    @Test func judgedIsRejectedWhereCodeCanCheck() {
        let v = validator(tools: [Tool(name: "files_move", effect: .localReversible, kinds: ["fileExists"])])
        let r = rejection(v, draft([step(postcondition: .judged(rubric: "moved"))]))
        #expect(r?.text.contains("uses judged") == true)
        // Allowed where no tool of the set can be checked by code.
        #expect(rejection(validator(), draft([step(postcondition: .judged(rubric: "moved"))])) == nil)
    }

    @Test func foldersOutsideTheRootsAreRejected() {
        let r = rejection(validator(), draft([step()], folders: ["/etc"]))
        #expect(r?.text.contains("outside the folders") == true)
    }

    @Test func visionWithoutScreenRecordingIsRejected() {
        let r = rejection(validator(vision: false), draft([step(toolset: "vision", surface: .vision, app: "com.apple.Preview",
                                                                 postcondition: .judged(rubric: "rotated"))]))
        #expect(r?.text.contains("not available") == true)
    }

    @Test func aLowerRungThanNecessaryIsSentBackOnceOnly() {
        let d = draft([step(toolset: "ax", surface: .ax, app: "com.apple.Notes", postcondition: .judged(rubric: "note made"))])
        #expect(rejection(validator(direct: ["com.apple.Notes"]), d) == .lowerRung(
            "Step 1 (Step 1) is planned on the ax surface, but direct-API tools exist for com.apple.Notes. Re-plan it on the native surface."))
        #expect(rejection(validator(direct: ["com.apple.Notes"], lowerRung: false), d) == nil)
    }

    @Test func aReplanKeepsTheDoneStepsAndNumbersAfterThem() throws {
        let (_, first) = try validator().validate(draft([step(1, effect: .read, actionClass: "read.local", postcondition: nil)])).get()
        var done = first
        done[0].step.status = .verified
        let (plan, planned) = try validator().validate(draft([step(2, dependsOn: [1])]), done: done, revision: 1).get()
        #expect(plan.steps.map(\.id) == [1, 2] && plan.revision == 1)
        #expect(planned[0].step.status == .verified)
        #expect(rejection(validator(), PlanDraft(clarifications: [], assumptions: [], steps: [step(1)], commitments: PlanCommitments(),
                                                 budgetProfile: "quick")) == nil)
    }

    @Test func toolSetMembershipIsByNameWithSystemAsTheCatchAll() {
        #expect(Toolsets.contains("files", tool: "files_move"))
        #expect(!Toolsets.contains("files", tool: "notes_create"))
        #expect(Toolsets.contains("notes-docs", tool: "notes_create"))
        #expect(Toolsets.contains("mail", tool: "contacts_find") && Toolsets.contains("calendar", tool: "contacts_find"))
        #expect(Toolsets.contains("web", tool: "safari_tab_text"))
        #expect(Toolsets.contains("system", tool: "some_new_tool"))
        #expect(!Toolsets.contains("files", tool: "some_new_tool"))
        #expect(Toolsets.contains("vision", tool: "ax_press_at") && !Toolsets.contains("ax", tool: "ax_press_at"))
        #expect(Toolsets.allowance(toolset: "web", surface: .native) == 30 && Toolsets.allowance(toolset: "files", surface: .native) == 12)
    }
}

/// The planner through the engine.
@MainActor @Suite(.timeLimit(.minutes(5))) struct PlannerEngineTests {
    @Test func anInvalidPlanIsSentBackInTheSameConversation() async {
        let bad = ScriptedAutopilotModel.textTurn("not a plan")
        let h = Harness(model: TestModel([.turn(bad), Turns.plan(), Turns.finish()]))
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        let second = h.model.planRequests[1]
        #expect(second.messages.count == 3)
        #expect(second.messages[2]["content"]?.stringValue?.contains("The engine rejected this plan") == true)
        #expect(h.log(id).contains { $0["type"]?.stringValue == "plan_rejected" })
        h.engine.stop(id)
    }

    @Test func threeInvalidPlansFailTheTask() async {
        let bad = ScriptedAutopilotModel.Step.turn(ScriptedAutopilotModel.textTurn("{}"))
        let h = Harness(model: TestModel([bad, bad, bad]))
        let id = h.engine.submit(instruction: "x")
        await h.until("failed") { h.state(id) == .done(.failed) }
        #expect(h.snapshot(id)?.summary?.hasPrefix("A background task could not make a valid plan") == true)
    }

    @Test func clarificationsAskTheUserBeforeThePlanCard() async {
        let h = Harness(model: TestModel([Turns.plan(clarifications: ["Which Friday: 4 or 11 December?"]), Turns.plan(), Turns.finish()]))
        let id = h.engine.submit(instruction: "dinner with Sam on Friday")
        await h.until("question") { h.state(id) == .awaitingUser(.question) }
        #expect(h.snapshot(id)?.pending?.prompt == "Which Friday: 4 or 11 December?")
        #expect(h.snapshot(id)?.pending?.requestKind == .clarification)
        h.engine.answer(.text("the 11th"), for: id)
        await h.until("plan card") { h.state(id) == .awaitingStart }
        let replan = h.model.planRequests[1].messages[0]["content"]?.stringValue ?? ""
        #expect(replan.contains("The user answered: the 11th"))
        h.engine.stop(id)
    }

    @Test func skipPlanCardStillWorksOnTheNewPlan() async {
        let list = FakeTool("files_list")
        let h = Harness(model: TestModel([Turns.plan(effects: [.read]), Turns.call("files_list"), Turns.finish()]), tools: [list])
        h.settings.set(.autopilotSkipPlanCard, true)
        let id = h.engine.submit(instruction: "list")
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.log(id).contains { $0["type"]?.stringValue == "plan_approved" && $0["by"]?.stringValue == "setting" })
        #expect(list.runs == 1)
    }

    @Test func skipPlanCardStillShowsAPlanThatAsks() async {
        let h = Harness(model: TestModel([Turns.plan(effects: [.destructive]), Turns.finish()]), tools: [FakeTool("files_trash", effect: .destructive)])
        h.settings.set(.autopilotSkipPlanCard, true)
        let id = h.engine.submit(instruction: "trash it")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        h.engine.stop(id)
    }

    @Test func thePlanCarriesItsDataToTheSnapshotAndTheLog() async {
        let h = Harness(model: TestModel([Turns.plan(apps: [nil, nil], effects: [.read, .localReversible], produces: [["shots"], []],
                                                     dependsOn: [[], [1]])]))
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        let plan = h.snapshot(id)?.plan
        #expect(plan?.steps.map(\.status) == [.pending, .pending])
        #expect(plan?.steps[1].dependsOn == [1])
        #expect(plan?.steps[1].postcondition == .judged(rubric: "Step 2 did what it says"))
        #expect(plan?.budgetProfile == "quick")
        let logged = h.log(id).first { $0["type"]?.stringValue == "plan" }?["plan"]
        #expect(logged?["steps"]?.arrayValue?.first?["toolset"]?.stringValue == "files")
        #expect(logged?["steps"]?.arrayValue?.first?["produces"] == ["shots"])
        h.engine.stop(id)
    }
}
