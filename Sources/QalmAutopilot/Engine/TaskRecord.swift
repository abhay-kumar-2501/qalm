import Foundation
import QalmCore

/// One task's mutable state, owned by the engine on the main actor.
@MainActor final class TaskRecord {
    let id: TaskID
    var snapshot: AutopilotTaskSnapshot
    let journal: UndoJournal
    let log: AuditLog
    let toolState = EngineToolState()
    var taint: TaintTracker

    /// The actor's frozen system prompt (PRD 4.6), the same for every step of the task.
    var actSystem = ""
    /// The engine's tier 2 and tier 3 tools for this task, in their fixed order.
    var engineToolList: [any EngineTool] = []
    var engineTools: [String: any EngineTool] = [:]

    var plan: AutopilotPlan?
    /// The plan's steps with their tool sets and outputs, in order (`plan.steps` mirrors them).
    var planned: [PlannedStep] = []
    var approved = false
    var blackboard = Blackboard()
    /// One line per finished step, for later briefs and the receipt.
    var stepSummaries: [Int: String] = [:]
    /// Per-call post-conditions that held, per step id: the goal check re-reads them.
    var heldConditions: [Int: [Postcondition]] = [:]
    /// The step conversation running now.
    var conversation: StepConversation?
    /// What the user submitted (PRD 3), kept in `task.json`.
    var submission: AutopilotSubmission
    /// Per step id: the journal length when its conversation opened (a resumed step keeps the
    /// original, so a rollback undoes the whole step).
    var journalStart: [Int: Int] = [:]
    /// Per step id: conversations opened so far.
    var conversationCount: [Int: Int] = [:]
    /// Standing grants that let calls run without asking (PRD 8.2), one entry per use.
    var grantsUsed: [AutonomyGrant] = []
    /// The injection scanner had a confirmed hit: grants no longer apply (PRD 8.5).
    var injectionConfirmed = false
    /// Outward actions and file operations so far (PRD 8.2 rate limits).
    var outwardCount = 0
    var fileOps = 0
    /// File operations the user already allowed in bulk previews.
    var fileOpsApproved = 0
    /// Per grant id: items done under it in this task (`maxPerRun`).
    var grantItems: [String: Int] = [:]
    /// Receipt lines for outward, destructive and settings calls: confirmed or under a grant.
    var receiptOutward: [String] = []
    /// Dry run (PRD 8.10): the overlay simulated changes live in. Nil in a real run.
    var overlay: DryRunOverlay?
    /// Every changing call that ran (or, in a dry run, was simulated), as its `dryRun(input:)`
    /// text: the report a dry run and the real run are compared on.
    var effects: [DryRunOverlay.Effect] = []
    /// Trusted-store answers this task already looked up (address to "is a contact").
    var contactCache: [String: Bool] = [:]
    /// Addresses of the names the pinned commitments list, from contacts.
    var nameAddresses: [String: [String]] = [:]
    /// What pinning dropped from the planner's commitments (PRD 8.4), for the log.
    var pinnedDropped: [String] = []
    /// Where a resumed task picks up (PRD 4.9), consumed by the first step it runs.
    var resume: ResumePoint?
    /// The one interruption notification was shown.
    var resumeNotified = false
    /// Changing calls so far, for idempotency keys.
    var intentSeq = 0
    /// The user's answers to the planner's clarifications.
    var clarifications: [String] = []
    var replans = 0
    /// Forced re-plans for a stall, per step position (PRD 6.4: a second stall asks).
    var stallsByStep: [Int: Int] = [:]
    var burnAsked = false
    var userSkipped = false
    var lowerRungUsed = false
    /// Cache reads over step turns after the first, for the hit rate (PRD 4.6 item 7).
    var cacheReadTokens = 0
    var cachePromptTokens = 0

    var runner: Task<Void, Never>?
    var waiter: CheckedContinuation<AutopilotAnswer, Never>?
    var pauseWaiter: CheckedContinuation<Void, Never>?
    var pauseRequested = false
    var stopped = false

    // Budgets (10A.4), extended by "Continue" at a budget pause.
    var maxRounds: Int
    var maxActiveSeconds: Double
    var maxUSD: Double
    var dailyExtraUSD: Double = 0

    var activeSince: Date?
    var activeAccumulated: TimeInterval = 0

    /// The app the user was in when the task started; restored once if a target activates itself.
    var userApp: String?
    /// The app the task was typed in front of (from `submit(instruction:originApp:)`).
    var originApp: AutopilotTaskOrigin?
    var reactivatedOnce = false

    // Phase 4a (AutopilotEngine+Parallel.swift).
    /// The leases of the step running now.
    var stepKeys: [ResourceKey: LeaseMode] = [:]
    /// Approved and waiting for a slot since then.
    var slotSince: Date?
    /// The user's new words, applied at the next action boundary.
    var steerText: String?
    /// A long question gave the step's leases back; they are taken again on the answer.
    var askTimer: Task<Void, Never>?
    var yieldMark: Int?

    init(id: TaskID, instruction: String, journal: UndoJournal, log: AuditLog,
         maxRounds: Int, maxActiveSeconds: Double, maxUSD: Double) {
        self.id = id
        self.snapshot = AutopilotTaskSnapshot(id: id, instruction: instruction)
        self.submission = AutopilotSubmission(instruction: instruction)
        self.journal = journal
        self.log = log
        self.taint = TaintTracker(instruction: instruction)
        self.maxRounds = maxRounds
        self.maxActiveSeconds = maxActiveSeconds
        self.maxUSD = maxUSD
    }

    var state: AutopilotTaskState { snapshot.state }

    /// Re-plans per task (PRD 4.4).
    static let maxReplans = 2
    var isActive: Bool { !snapshot.state.isFinished && snapshot.state != .queued }

    func elapsed(now: Date) -> TimeInterval {
        activeAccumulated + (activeSince.map { now.timeIntervalSince($0) } ?? 0)
    }
}

/// What handling one tool call produced.
enum CallOutcome {
    case result(String, isError: Bool, image: Data?)
    /// The task stopped or ended during the call; nothing more is sent.
    case halt

    static func error(_ text: String) -> CallOutcome { .result(text, isError: true, image: nil) }
    static func ok(_ text: String) -> CallOutcome { .result(text, isError: false, image: nil) }
}

/// One step's conversation with the actor (PRD 4.3 "Act", 4.6): append-only, a frozen system
/// prompt and tool list, one model. Closed for good when the step ends; only its outputs and a
/// one-line summary reach later steps.
@MainActor final class StepConversation {
    enum End: Equatable {
        case verified(String)
        case finished(AutopilotOutcome, String, [String])
        case skipped
        case replanned
        case halt
    }

    /// Position in `TaskRecord.planned`.
    let index: Int
    let stepID: Int
    let toolset: String
    let tools: [JSON]
    let offered: Set<String>
    var messages: [JSON]
    let allowance: Int
    /// Journal entries before the step: a failed post-condition undoes everything after.
    let journalStart: Int
    /// 1 for the step's first conversation; a resumed step opens the next (PRD 4.9 rule 4).
    let attempt: Int
    /// Opened by a resume.
    let resumed: Bool
    /// Messages already appended to `steps/<n>/conversation.jsonl`.
    var persisted = 0

    var actions = 0
    var turns = 0
    var pauseTurns = 0
    var continuedAfterMaxTokens = false
    var detector = StallDetector()
    var wrongEffects = 0
    var groundingMisses = 0
    var changingCalls = 0
    /// Changing calls no code could check; the step's verification must then read the state.
    var uncheckedChanges = 0
    /// What the step's calls returned, for the verifier (untrusted).
    var material: [String] = []
    var pendingNote: String?
    var pendingFailure: FailureRecord?
    var end: End?

    init(index: Int, stepID: Int, toolset: String, tools: [JSON], offered: Set<String>, brief: String,
         allowance: Int, journalStart: Int, attempt: Int = 1, resumed: Bool = false) {
        self.attempt = attempt
        self.resumed = resumed
        self.index = index
        self.stepID = stepID
        self.toolset = toolset
        self.tools = tools
        self.offered = offered
        self.messages = [["role": "user", "content": .string(brief)]]
        self.allowance = allowance
        self.journalStart = journalStart
    }
}
