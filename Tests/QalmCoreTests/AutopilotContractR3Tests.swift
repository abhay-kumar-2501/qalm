import Foundation
import Testing
@testable import QalmCore

// Autopilot contract r3 (PRD 12.1): the additive types, the new members of the v2 types and the
// defaults that keep v2 conformers compiling and behaving as before.

private func roundTrip<T: Codable & Equatable>(_ value: T, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let data = try JSONEncoder().encode(value)
    let back = try JSONDecoder().decode(T.self, from: data)
    #expect(back == value, sourceLocation: sourceLocation)
}

/// A v2-style tool: only the members v2 required.
private struct MinimalTool: AutopilotTool {
    let name = "minimal"
    let description = "A v2 tool."
    let inputSchema: JSON = ["type": "object"]
    let tier: AutopilotTier
    let effect: ToolEffect
    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput { AutopilotToolOutput(content: "ok") }
}

/// A v2-style controller: only the members v2 required.
@MainActor private final class MinimalController: AutopilotControlling {
    var submitted: [(String, AutopilotTaskOrigin?)] = []
    var tasks: [AutopilotTaskSnapshot] = []

    func submit(instruction: String) -> TaskID {
        submitted.append((instruction, nil))
        return TaskID()
    }

    func submit(instruction: String, originApp: AutopilotTaskOrigin?) -> TaskID {
        submitted.append((instruction, originApp))
        return TaskID()
    }

    func approvePlan(_ id: TaskID) {}
    func revisePlan(_ id: TaskID, instruction: String) {}
    func pause(_ id: TaskID) {}
    func resume(_ id: TaskID) {}
    func stop(_ id: TaskID) {}
    func answer(_ answer: AutopilotAnswer, for id: TaskID) {}
    func undo(_ id: TaskID) {}
    func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken { ObservationToken {} }
}

private struct StubEvaluator: PostconditionEvaluating {
    let kinds: Set<String>
    let tag: String
    func evaluate(_ condition: Postcondition) async -> PostconditionResult { .holds(tag) }
}

@Suite struct AutopilotContractR3Tests {
    // MARK: Tiers

    @Test(arguments: [
        (AutopilotTier.directAPI, "API", 1, ToolSurface.native),
        (.accessibility, "AX", 2, .ax),
        (.web, "WEB", 3, .web),
        (.vision, "VISION", 4, .vision),
        (.isolated, "VM", 5, .isolated),
    ])
    func tierChipLadderRankAndSurface(tier: AutopilotTier, chip: String, rank: Int, surface: ToolSurface) {
        #expect(tier.chip == chip)
        #expect(tier.ladderRank == rank)
        #expect(tier.surface == surface)
    }

    @Test func tierComparableStaysByRawValueWhileTheLadderDiffers() {
        #expect(AutopilotTier.allCases.count == 5)
        #expect(AutopilotTier.directAPI < .accessibility && AutopilotTier.accessibility < .vision)
        #expect(AutopilotTier.vision < .web && AutopilotTier.web < .isolated)
        #expect(AutopilotTier.allCases.sorted() == [.directAPI, .accessibility, .vision, .web, .isolated])
        // The ladder prefers web over vision, the raw-value order does not.
        #expect(AutopilotTier.web.ladderRank < AutopilotTier.vision.ladderRank)
        #expect(AutopilotTier.allCases.sorted { $0.ladderRank < $1.ladderRank } == [.directAPI, .accessibility, .web, .vision, .isolated])
        #expect(AutopilotTier.web.rawValue == 4 && AutopilotTier.isolated.rawValue == 5)
    }

    // MARK: Hold and wait reasons, request kinds

    @Test func holdReasonsAreAllThereAndCodable() throws {
        #expect(Set(AutopilotHoldReason.allCases.map(\.rawValue))
            == ["courtesy", "locked", "thermal", "battery", "offline", "resourceBusy", "rateLimited", "critical"])
        for reason in AutopilotHoldReason.allCases { try roundTrip(reason) }
        #expect(AutopilotTaskState.waiting(.thermal) != .waiting(.battery))
        #expect(!AutopilotTaskState.waiting(.offline).isFinished)
    }

    @Test(arguments: [
        (AutopilotWaitReason.confirmation, AutopilotRequestKind.confirmation),
        (.budget, .confirmation),
        (.resume, .confirmation),
        (.question, .clarification),
        (.handover, .handoff(kind: "user")),
        (.outOfScope, .widening),
        (.proposal, .proposal),
    ])
    func requestKindFromEveryWaitReason(reason: AutopilotWaitReason, kind: AutopilotRequestKind) {
        #expect(AutopilotRequestKind(reason) == kind)
        #expect(AutopilotPendingRequest(reason: reason, prompt: "p").requestKind == kind)
    }

    @Test func everyWaitReasonIsCoveredAndAnExplicitKindWins() {
        #expect(Set(AutopilotWaitReason.allCases.map(\.rawValue))
            == ["confirmation", "question", "handover", "outOfScope", "budget", "proposal", "resume"])
        let request = AutopilotPendingRequest(reason: .question, prompt: "p", requestKind: .unverified)
        #expect(request.requestKind == .unverified)
    }

    @Test func requestKindCodableRoundTrip() throws {
        let kinds: [AutopilotRequestKind] = [.confirmation, .widening, .handoff(kind: "2fa"), .proposal, .clarification, .unverified]
        for kind in kinds { try roundTrip(kind) }
    }

    // MARK: Answers

    @Test func answersThatApprove() {
        let grant = AutonomyGrant(actionClass: "send.email", target: .app("com.apple.mail"), origin: "test")
        #expect(AutopilotAnswer.approve.approves)
        #expect(AutopilotAnswer.rememberAndApprove.approves)
        #expect(AutopilotAnswer.grant(grant).approves)
        #expect(!AutopilotAnswer.decline.approves)
        #expect(!AutopilotAnswer.choice("Allow once").approves)
        #expect(!AutopilotAnswer.text("yes").approves)
    }

    // MARK: Postconditions

    private static let when = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static var every: [Postcondition] {
        [.fileExists(path: "/a", minSize: 3, sha256: "ab"), .fileAbsent(path: "/b"), .folderContains(path: "/c", count: 2),
         .eventExists(identifier: "E1", title: "Dinner", start: when), .reminderExists(identifier: nil, title: "Call"),
         .noteContains(identifier: "N1", text: "hi"),
         .mailDraftExists(recipients: ["a@b.co"], subjectContains: "Invoice", bodyHash: nil), .mailInSent(messageID: "M1"),
         .axValue(app: "com.apple.TextEdit", selector: "node:3", equals: "x"), .axExists(app: "a", selector: "node:1"),
         .domExists(selector: "#go", text: nil), .urlMatches(pattern: "^https://"), .blackboardHas(key: "k"),
         .verbResult(verb: "v"), .judged(rubric: "looks right"),
         .all([.fileAbsent(path: "/x"), .any([.blackboardHas(key: "k"), .judged(rubric: "r")])]),
         .any([.fileAbsent(path: "/y")])]
    }

    @Test func postconditionsRoundTripIncludingNestingAndDates() throws {
        for condition in Self.every { try roundTrip(condition) }
        let nested = Postcondition.all([.eventExists(identifier: nil, title: "T", start: Self.when),
                                        .any([.all([.fileAbsent(path: "/deep")]), .judged(rubric: "r")])])
        let back = try JSONDecoder().decode(Postcondition.self, from: JSONEncoder().encode(nested))
        #expect(back == nested)
        guard case .all(let parts) = back, case .eventExists(_, _, let start?) = parts[0] else {
            Issue.record("decoded shape changed")
            return
        }
        #expect(start == Self.when)
    }

    @Test func postconditionKindNames() {
        let names = Self.every.map(\.kind)
        #expect(names == ["fileExists", "fileAbsent", "folderContains", "eventExists", "reminderExists", "noteContains",
                          "mailDraftExists", "mailInSent", "axValue", "axExists", "domExists", "urlMatches", "blackboardHas",
                          "verbResult", "judged", "all", "any"])
    }

    @Test func onlyJudgedIsNotDeterministicAnywhereInTheTree() {
        #expect(Postcondition.fileAbsent(path: "/x").isDeterministic)
        #expect(!Postcondition.judged(rubric: "r").isDeterministic)
        #expect(Postcondition.all([.fileAbsent(path: "/x"), .blackboardHas(key: "k")]).isDeterministic)
        #expect(!Postcondition.all([.fileAbsent(path: "/x"), .judged(rubric: "r")]).isDeterministic)
        #expect(!Postcondition.any([.all([.any([.judged(rubric: "r")])])]).isDeterministic)
        #expect(Postcondition.all([]).isDeterministic)
    }

    @Test func kindsCollectsEveryNameInTheTree() {
        #expect(Postcondition.fileAbsent(path: "/x").kinds == ["fileAbsent"])
        let tree = Postcondition.all([.fileAbsent(path: "/x"), .any([.judged(rubric: "r"), .axExists(app: "a", selector: "1")])])
        #expect(tree.kinds == ["all", "fileAbsent", "any", "judged", "axExists"])
    }

    @Test func postconditionResultEvidence() {
        #expect(PostconditionResult.holds("a").evidence == "a")
        #expect(PostconditionResult.fails("b").evidence == "b")
        #expect(PostconditionResult.unknown("c").evidence == "c")
        #expect(PostconditionResult.holds("a") != .fails("a"))
    }

    // MARK: Small types

    @Test func actionClassEncodesAsABareString() throws {
        let data = try JSONEncoder().encode(ActionClass("send.email"))
        #expect(String(decoding: data, as: UTF8.self) == "\"send.email\"")
        #expect(try JSONDecoder().decode(ActionClass.self, from: data) == "send.email")
        let literal: ActionClass = "delete.trash"
        #expect(literal.rawValue == "delete.trash" && literal.description == "delete.trash")
        #expect(ActionClass(rawValue: "x") == ActionClass("x"))
        // As a dictionary key holder and inside a set.
        let set: Set<ActionClass> = ["a", "b", "a"]
        #expect(set.count == 2)
        let array = try JSONEncoder().encode([ActionClass("a"), ActionClass("b")])
        #expect(String(decoding: array, as: UTF8.self) == "[\"a\",\"b\"]")
    }

    @Test func toolSurfaceAndIdempotencyRawValues() throws {
        #expect(ToolSurface.allCases.map(\.rawValue) == ["native", "ax", "web", "vision", "system", "isolated"])
        #expect(ToolIdempotency.nonIdempotent.rawValue == "nonIdempotent")
        try roundTrip(ToolIdempotency.checkable)
        #expect(AutonomyLevel.allCases.map(\.rawValue) == [0, 1, 2, 3])
        try roundTrip(AutonomyLevel.confirmOutward)
    }

    @Test func taintLabelRoundTrips() throws {
        try roundTrip(TaintLabel(kind: .untrusted, source: "mail: hi"))
        try roundTrip(TaintLabel(kind: .user))
        #expect(TaintLabel(kind: .user) != TaintLabel(kind: .trusted))
    }

    @Test func autonomyGrantRoundTripsEveryTarget() throws {
        let targets: [AutonomyGrant.Target] = [.app("com.apple.mail"), .site("example.com"), .folder(URL(fileURLWithPath: "/tmp/x")),
                                                .shortcut("Mail it"), .mcpTool(server: "s", tool: "t")]
        for target in targets {
            let grant = AutonomyGrant(id: "g1", actionClass: "send.email", target: target,
                                      constraints: .init(recipientRule: "only @uni.edu", maxPerDay: 3, fileFilter: "*.pdf",
                                                         expiresAt: Self.when),
                                      createdAt: Self.when, origin: "Settings", uses: 2)
            try roundTrip(grant)
        }
        let plain = AutonomyGrant(actionClass: "x", target: .app("a"), origin: "o")
        #expect(plain.uses == 0 && plain.constraints == AutonomyGrant.Constraints() && !plain.id.isEmpty)
    }

    @Test func submissionRoundTripsAndHasDefaults() throws {
        let plain = AutopilotSubmission(instruction: "tidy my desktop")
        #expect(plain.entry == .commandBar && plain.attachments.isEmpty && plain.contextNote == nil)
        #expect(plain.originApp == nil && plain.autonomy == nil && !plain.dryRun && plain.jobID == nil && !plain.remember)
        try roundTrip(plain)
        let full = AutopilotSubmission(instruction: "send it", entry: .followUp, attachments: [URL(fileURLWithPath: "/tmp/a.pdf")],
                                       contextNote: "from chat", originApp: AutopilotTaskOrigin(pid: 42, bundleID: "com.apple.mail"),
                                       autonomy: .useGrants, dryRun: true, jobID: "job1", remember: true)
        try roundTrip(full)
        #expect(AutopilotSubmission.Entry.allCases.map(\.rawValue)
            == ["commandBar", "hotkey", "voice", "chat", "drop", "intent", "job", "followUp"])
    }

    @Test func planCommitmentsRoundTrip() throws {
        #expect(PlanCommitments() == PlanCommitments(actionClasses: [], recipients: [], recipientRule: nil, sites: [], folders: [],
                                                     maxOutwardActions: 0))
        try roundTrip(PlanCommitments(actionClasses: ["send.email", "delete.trash"], recipients: ["a@b.co"], recipientRule: "only @b.co",
                                      sites: ["example.com"], folders: [URL(fileURLWithPath: "/tmp/f")], maxOutwardActions: 2))
    }

    @Test func receiptRoundTripsAndDefaultsToEmpty() throws {
        let empty = AutopilotReceipt()
        #expect(empty.done.isEmpty && empty.notDone.isEmpty && empty.outward.isEmpty && empty.costUSD == 0)
        try roundTrip(empty)
        try roundTrip(AutopilotReceipt(done: ["a"], notDone: ["b"], outward: ["c"], undoable: ["d"], notUndoable: ["e"], costUSD: 0.42))
    }

    @Test func jobSummaryDefaults() {
        let job = AutopilotJobSummary(id: "j", title: "Weekly", schedule: "Every Monday at 9:00")
        #expect(job.enabled && job.nextRun == nil && job.lastRun == nil && job.lastOutcome == nil)
        #expect(job == AutopilotJobSummary(id: "j", title: "Weekly", schedule: "Every Monday at 9:00"))
    }

    @Test func undoEntryR3CasesRoundTrip() throws {
        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let entries: [UndoEntry] = [
            .modifiedFile(original: url, backup: URL(fileURLWithPath: "/tmp/backup/a.txt")),
            .modifiedEvent(identifier: "E1", before: Data("before".utf8)),
            .mailMoved(messageID: "M1", from: "INBOX"),
            .mailFlagged(messageID: "M2", before: Data([1, 2, 3])),
            .createdContact(identifier: "C1"),
            .downloaded(url),
            .wroteMemory(path: "memory.md", before: nil),
            .wroteMemory(path: "memory.md", before: Data("old".utf8)),
            .createdJob(identifier: "J1"),
            // v2 cases still decode.
            .moved(from: url, to: url), .created(url), .createdDraft(identifier: "D"), .other(description: "d", payload: "p"),
        ]
        for entry in entries { try roundTrip(entry) }
        #expect(UndoEntry.wroteMemory(path: "m", before: nil) != .wroteMemory(path: "m", before: Data()))
    }

    // MARK: v2-style tool defaults

    @Test func aV2ToolGetsTheR3Defaults() {
        let local = MinimalTool(tier: .accessibility, effect: .localReversible)
        #expect(local.surface == .ax)
        #expect(local.actionClass(for: [:]) == nil)
        #expect(local.postcondition(input: [:], output: AutopilotToolOutput(content: "x")) == nil)
        #expect(local.idempotency == .checkable)
        #expect(!local.parallelSafe)
        #expect(local.supportedPostconditions.isEmpty)
        #expect(local.dryRun(input: [:]) == local.describe(input: [:]) && local.dryRun(input: [:]) == "minimal")

        let outward = MinimalTool(tier: .directAPI, effect: .outward)
        #expect(outward.surface == .native)
        #expect(outward.idempotency == .nonIdempotent)
        #expect(!outward.parallelSafe)

        let read = MinimalTool(tier: .vision, effect: .read)
        #expect(read.surface == .vision)
        #expect(read.parallelSafe)
        #expect(read.idempotency == .checkable)

        #expect(MinimalTool(tier: .directAPI, effect: .destructive).idempotency == .checkable)
        #expect(MinimalTool(tier: .web, effect: .read).surface == .web)
        #expect(MinimalTool(tier: .isolated, effect: .read).surface == .isolated)
    }

    @Test func dryRunFollowsACustomDescribe() {
        struct Describing: AutopilotTool {
            let name = "d"
            let description = "d"
            let inputSchema: JSON = ["type": "object"]
            let tier = AutopilotTier.directAPI
            let effect = ToolEffect.read
            func describe(input: JSON) -> String { "Move 3 files" }
            func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput { AutopilotToolOutput(content: "") }
        }
        #expect(Describing().dryRun(input: [:]) == "Move 3 files")
    }

    // MARK: Registry evaluators

    @MainActor @Test func registeringAnEvaluatorReplacesOneSharingAKind() async {
        let registry = AutopilotToolRegistry()
        #expect(registry.evaluators.isEmpty)
        registry.registerEvaluator(StubEvaluator(kinds: ["eventExists", "reminderExists"], tag: "first"))
        registry.registerEvaluator(StubEvaluator(kinds: ["mailDraftExists"], tag: "mail"))
        #expect(registry.evaluators.count == 2)
        registry.registerEvaluator(StubEvaluator(kinds: ["reminderExists"], tag: "second"))
        #expect(registry.evaluators.count == 2)
        #expect(registry.evaluators.map(\.kinds) == [["mailDraftExists"], ["reminderExists"]])
        let result = await registry.evaluators.last?.evaluate(.reminderExists(identifier: nil, title: "x"))
        #expect(result == .holds("second"))
    }

    // MARK: Controlling defaults

    @MainActor @Test func theDefaultStructuredSubmitForwardsInstructionAndOrigin() {
        let controller = MinimalController()
        let origin = AutopilotTaskOrigin(pid: 7, bundleID: "com.apple.Safari")
        _ = controller.submit(AutopilotSubmission(instruction: "do it", originApp: origin))
        _ = controller.submit(AutopilotSubmission(instruction: "again"))
        #expect(controller.submitted.count == 2)
        #expect(controller.submitted[0].0 == "do it" && controller.submitted[0].1 == origin)
        #expect(controller.submitted[1].0 == "again" && controller.submitted[1].1 == nil)
    }

    @MainActor @Test func theOtherControllerDefaultsDoNothing() async {
        let controller = MinimalController()
        let id = TaskID()
        controller.resumeInterrupted(id)
        controller.takeOver(id)
        controller.handBack(id)
        controller.stopAll()
        #expect(controller.jobs.isEmpty)
        #expect(await controller.receipt(for: id) == nil)
        #expect(await controller.stepLog(for: id).isEmpty)
        #expect(controller.submitted.isEmpty && controller.tasks.isEmpty)
    }

    @MainActor @Test func theV2SubmitWithOriginDefaultForwardsToPlainSubmit() {
        // NoAutopilot only implements submit(instruction:), so the origin variant uses the default.
        let none = NoAutopilot()
        let id = none.submit(instruction: "x", originApp: AutopilotTaskOrigin(pid: 1))
        #expect(none.tasks.first?.id == id && none.tasks.first?.instruction == "x")
        let structured = none.submit(AutopilotSubmission(instruction: "y"))
        #expect(none.tasks.first?.id == structured && none.tasks.first?.instruction == "y")
        #expect(none.jobs.isEmpty)
    }

    // MARK: Value types

    @Test func toolOutputR3Defaults() {
        let out = AutopilotToolOutput(content: "c")
        #expect(out.evidence.isEmpty && out.taint.isEmpty && !out.untrusted && !out.isError && out.resultLinks.isEmpty)
        let withEvidence = AutopilotToolOutput(content: "c", evidence: ["id": "E1"], taint: [TaintLabel(kind: .privateData)])
        #expect(withEvidence.evidence["id"] == "E1" && withEvidence.taint.count == 1)
        #expect(AutopilotToolOutput.error("bad").isError)
    }

    @Test func planStepR3Defaults() {
        let step = AutopilotPlanStep(id: 1, title: "t", tier: .accessibility)
        #expect(step.surface == .ax && step.actionClass == nil && step.dependsOn.isEmpty && step.postcondition == nil)
        #expect(step.status == .pending && step.site == nil)
        #expect(AutopilotPlanStep(id: 2, title: "t").surface == .native)
        #expect(AutopilotPlanStep(id: 3, title: "t", tier: .web).surface == .web)
        // An explicit surface wins over the tier's.
        #expect(AutopilotPlanStep(id: 4, title: "t", tier: .directAPI, surface: .system).surface == .system)
        #expect(StepStatus.allCases.map(\.rawValue) == ["pending", "running", "verified", "failed", "skipped"])
    }

    @Test func planAndScopeR3Defaults() {
        let scope = AutopilotScope()
        #expect(scope.sites.isEmpty && scope.commitments == nil)
        let plan = AutopilotPlan(steps: [], scope: scope)
        #expect(plan.assumptions.isEmpty && plan.commitments == nil && plan.budgetProfile == "standard" && plan.revision == 0)
        let commitments = PlanCommitments(maxOutwardActions: 1)
        let scoped = AutopilotScope(sites: ["example.com"], commitments: commitments)
        #expect(scoped.sites == ["example.com"] && scoped.commitments == commitments)
    }

    @Test func pendingRequestAndSnapshotR3Defaults() {
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "p")
        #expect(request.actionClass == nil && request.suggestedGrant == nil && request.taint.isEmpty)
        #expect(request.requestKind == .confirmation)
        let snapshot = AutopilotTaskSnapshot(id: TaskID(), instruction: "i")
        #expect(snapshot.entry == .commandBar && snapshot.surface == nil && snapshot.receipt == nil)
        #expect(!snapshot.canResume && snapshot.jobID == nil && snapshot.cacheHitRate == nil)
        #expect(snapshot.state == .queued)
    }

    @Test func toolCallContextR3Defaults() {
        struct Journal: UndoJournaling { func record(_ entry: UndoEntry) {} }
        let context = AutopilotToolCallContext(taskID: TaskID(), scope: AutopilotScope(), journal: Journal())
        #expect(context.blackboard.isEmpty && !context.isDryRun && context.grantUsed == nil)
    }
}
