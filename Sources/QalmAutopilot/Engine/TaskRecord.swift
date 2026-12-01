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

    /// The conversation, append-only; assistant content exactly as received.
    var messages: [JSON] = []
    var system = ""
    /// Tool definitions, fixed for the task so the prompt-cache prefix stays stable.
    var toolDefinitions: [JSON] = []
    var offeredTools: Set<String> = []
    var engineTools: [String: any EngineTool] = [:]

    var plan: AutopilotPlan?
    var approved = false
    var finishedByTool: (outcome: AutopilotOutcome, summary: String, links: [String])?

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

    var verifyFailures: [String: Int] = [:]
    var tierReplanUsed = false
    var planNudges = 0
    var pauseTurnContinuations = 0
    /// The app the user was in when the task started; restored once if a target activates itself.
    var userApp: String?
    /// The app the task was typed in front of (from `submit(instruction:originApp:)`).
    var originApp: AutopilotTaskOrigin?
    var reactivatedOnce = false
    var stepPointer = 0

    init(id: TaskID, instruction: String, journal: UndoJournal, log: AuditLog,
         maxRounds: Int, maxActiveSeconds: Double, maxUSD: Double) {
        self.id = id
        self.snapshot = AutopilotTaskSnapshot(id: id, instruction: instruction)
        self.journal = journal
        self.log = log
        self.taint = TaintTracker(instruction: instruction)
        self.maxRounds = maxRounds
        self.maxActiveSeconds = maxActiveSeconds
        self.maxUSD = maxUSD
    }

    var state: AutopilotTaskState { snapshot.state }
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
