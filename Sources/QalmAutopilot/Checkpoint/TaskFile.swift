import CryptoKit
import Foundation
import QalmCore

/// `task.json`, schema `qalm.task/3` (PRD 4.9, Appendix A): the submission, the plan with
/// per-step status, commitments, grants used, budgets spent and the state. Written atomically
/// after every state change; enough to resume a task without its conversations.
struct TaskFile: Codable, Equatable, Sendable {
    static let schema = "qalm.task/3"

    /// `queued`, `planning`, `awaitingStart`, `running`, `paused`, `awaitingUser`, `waiting`,
    /// `interrupted` or `done`.
    enum State: String, Codable, Sendable {
        case queued, planning, awaitingStart, running, paused, awaitingUser, waiting, interrupted, done

        /// Rule 1: a task found in one of these at launch was cut off by a quit or a crash.
        var wasLive: Bool { [.running, .paused, .awaitingUser, .waiting].contains(self) }
    }

    struct Step: Codable, Equatable, Sendable {
        var id: Int
        var title: String
        var app: String?
        var tier: Int
        var surface: String
        var effect: String
        var asksConfirmation: Bool
        var actionClass: String?
        var dependsOn: [Int]
        var postcondition: Postcondition?
        var status: String
        var site: String?
        var toolset: String
        var produces: [String]
    }

    struct Scope: Codable, Equatable, Sendable {
        var apps: [String]
        var folders: [String]
        var maxEffect: String
        var allowedRoots: [String]
        var sites: [String]
        var commitments: PlanCommitments?
    }

    struct Plan: Codable, Equatable, Sendable {
        var steps: [Step]
        var scope: Scope
        var assumptions: [String]
        var budgetProfile: String
        var revision: Int
    }

    struct Budgets: Codable, Equatable, Sendable {
        var costUSD: Double
        var toolRounds: Int
        var activeSeconds: Double
        var inputTokens: Int
        var outputTokens: Int
        var cacheReadInputTokens: Int
        var cacheCreationInputTokens: Int
        var maxRounds: Int
        var maxActiveSeconds: Double
        var maxUSD: Double
        var dailyExtraUSD: Double
    }

    var schema = TaskFile.schema
    var id: String
    var submission: AutopilotSubmission
    /// The instruction now (the plan card may have edited it); the submission keeps the original.
    var instruction: String
    var state: State
    /// The wait or hold reason, or the outcome when `done`.
    var detail: String?
    /// Interactive tasks never resume by themselves (rule 1); job runs may.
    var interactive: Bool
    /// An approved plan with work left: Resume is offered.
    var resumable: Bool
    /// The one notification for this interruption was shown.
    var resumeNotified: Bool
    var approved: Bool
    var plan: Plan?
    /// Position in the plan of the step running when this was written.
    var currentStep: Int?
    var stepSummaries: [String: String]
    var heldConditions: [String: [Postcondition]]
    /// Per step id: the journal length when its latest conversation opened.
    var journalStart: [String: Int]
    /// Per step id: conversations opened so far (a resumed step opens another).
    var conversations: [String: Int]
    var commitments: PlanCommitments?
    var grantsUsed: [AutonomyGrant]
    var budgets: Budgets
    var clarifications: [String]
    var replans: Int
    var userSkipped: Bool
    var taintSources: [String]
    /// The taint tracker: untrusted values and their sources (nil in files written before it).
    var taint: TaintTracker.Saved? = nil
    /// Phase 2a (nil in older files): a confirmed injection hit, and the rate-limit counts.
    var injectionConfirmed: Bool? = nil
    var outwardCount: Int? = nil
    var fileOps: Int? = nil
    var fileOpsApproved: Int? = nil
    var grantItems: [String: Int]? = nil
    var receiptOutward: [String]? = nil
    var summary: String?
    var resultLinks: [String]
    var startedAt: Date?
    var updatedAt: Date

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension TaskFile.Plan {
    init(_ plan: AutopilotPlan, _ planned: [PlannedStep]) {
        steps = plan.steps.enumerated().map { i, s in
            TaskFile.Step(id: s.id, title: s.title, app: s.app, tier: s.tier.rawValue, surface: s.surface.rawValue,
                          effect: s.effect.rawValue, asksConfirmation: s.asksConfirmation, actionClass: s.actionClass?.rawValue,
                          dependsOn: s.dependsOn, postcondition: s.postcondition, status: s.status.rawValue, site: s.site,
                          toolset: planned.indices.contains(i) ? planned[i].toolset : Toolsets.defaultToolset(app: s.app, surface: s.surface),
                          produces: planned.indices.contains(i) ? planned[i].produces : [])
        }
        scope = TaskFile.Scope(apps: plan.scope.apps.sorted(), folders: plan.scope.folders.map(\.path),
                               maxEffect: plan.scope.maxEffect.rawValue, allowedRoots: plan.scope.allowedRoots.map(\.path),
                               sites: plan.scope.sites.sorted(), commitments: plan.scope.commitments)
        assumptions = plan.assumptions
        budgetProfile = plan.budgetProfile
        revision = plan.revision
    }

    /// The plan and its planned steps again. Nil when a value no longer parses (a newer schema).
    func restored() -> (AutopilotPlan, [PlannedStep])? {
        var steps: [AutopilotPlanStep] = []
        var planned: [PlannedStep] = []
        for s in self.steps {
            guard let tier = AutopilotTier(rawValue: s.tier), let effect = ToolEffect(rawValue: s.effect),
                  let surface = ToolSurface(rawValue: s.surface), let status = StepStatus(rawValue: s.status) else { return nil }
            let step = AutopilotPlanStep(id: s.id, title: s.title, app: s.app, tier: tier, effect: effect,
                                         asksConfirmation: s.asksConfirmation, surface: surface,
                                         actionClass: s.actionClass.map(ActionClass.init(rawValue:)), dependsOn: s.dependsOn,
                                         postcondition: s.postcondition, status: status, site: s.site)
            steps.append(step)
            planned.append(PlannedStep(step: step, toolset: s.toolset, produces: s.produces))
        }
        guard let maxEffect = ToolEffect(rawValue: scope.maxEffect) else { return nil }
        let scope = AutopilotScope(apps: Set(scope.apps), folders: scope.folders.map { URL(fileURLWithPath: $0) }, maxEffect: maxEffect,
                                   allowedRoots: scope.allowedRoots.map { URL(fileURLWithPath: $0) }, sites: Set(scope.sites),
                                   commitments: scope.commitments)
        let plan = AutopilotPlan(steps: steps, scope: scope, assumptions: assumptions, commitments: scope.commitments,
                                 budgetProfile: budgetProfile, revision: revision)
        return (plan, planned)
    }
}

/// `blackboard.json`: the typed step outputs with their taint labels, in write order.
struct BlackboardFile: Codable, Equatable, Sendable {
    static let schema = "qalm.blackboard/1"

    struct Entry: Codable, Equatable, Sendable {
        var key: String
        var value: JSON
        var step: Int
        var taint: [TaintLabel]
    }

    var schema = BlackboardFile.schema
    var entries: [Entry]

    init(_ board: Blackboard) {
        entries = board.order.compactMap { key in
            board[key].map { Entry(key: key, value: $0.value, step: $0.step, taint: Array($0.taint)) }
        }
    }

    var blackboard: Blackboard {
        var board = Blackboard()
        for e in entries { board.write(e.key, e.value, step: e.step, taint: Set(e.taint)) }
        return board
    }
}

/// `intent.json`: the write-ahead record of the single changing call in flight (PRD 4.9). Written
/// before the call runs; cleared (state `cleared`) after its post-condition was checked. Found
/// `inFlight` at resume, the call may or may not have landed.
struct IntentFile: Codable, Equatable, Sendable {
    static let schema = "qalm.intent/1"

    enum State: String, Codable, Sendable { case inFlight, cleared }

    var schema = IntentFile.schema
    var state: State
    var step: Int?
    var stepIndex: Int?
    var tool: String?
    /// SHA-256 of the input's canonical JSON.
    var inputHash: String?
    /// `<task>/<step>/<sequence>`: the same key whenever the same call is retried.
    var idempotencyKey: String?
    var idempotency: ToolIdempotency?
    var effect: String?
    /// The input, redacted by the credential filter, for a re-run of an idempotent call.
    var input: JSON?
    var describe: String?
    var startedAt: Date?

    static let cleared = IntentFile(state: .cleared)

    static func hash(_ input: JSON) -> String {
        "sha256:" + SHA256.hash(data: input.encoded()).map { String(format: "%02x", $0) }.joined()
    }
}

/// The task folder's checkpoint files (Appendix A), beside the audit log and the journal.
extension AuditStore {
    func directory(for id: TaskID) -> URL { root.appendingPathComponent(id.rawValue, isDirectory: true) }
    func taskFileURL(for id: TaskID) -> URL { directory(for: id).appendingPathComponent("task.json") }
    func blackboardURL(for id: TaskID) -> URL { directory(for: id).appendingPathComponent("blackboard.json") }
    func intentURL(for id: TaskID) -> URL { directory(for: id).appendingPathComponent("intent.json") }
    func conversationURL(for id: TaskID, step: Int) -> URL {
        directory(for: id).appendingPathComponent("steps/\(step)/conversation.jsonl")
    }

    func saveTask(_ file: TaskFile) {
        guard let data = try? TaskFile.encoder().encode(file) else { return }
        try? AtomicFile.write(data, to: taskFileURL(for: TaskID(rawValue: file.id)))
        writeProbe?("task.saved")
    }

    /// Nil for a v2 folder (no `task.json`) or another schema: history only, not resumable.
    func loadTask(_ id: TaskID) -> TaskFile? {
        guard let data = try? Data(contentsOf: taskFileURL(for: id)),
              let file = try? TaskFile.decoder().decode(TaskFile.self, from: data), file.schema == TaskFile.schema else { return nil }
        return file
    }

    func saveBlackboard(_ board: Blackboard, for id: TaskID) {
        guard let data = try? TaskFile.encoder().encode(BlackboardFile(board)) else { return }
        try? AtomicFile.write(data, to: blackboardURL(for: id))
        writeProbe?("blackboard.saved")
    }

    func loadBlackboard(_ id: TaskID) -> Blackboard? {
        guard let data = try? Data(contentsOf: blackboardURL(for: id)),
              let file = try? TaskFile.decoder().decode(BlackboardFile.self, from: data),
              file.schema == BlackboardFile.schema else { return nil }
        return file.blackboard
    }

    func writeIntent(_ intent: IntentFile, for id: TaskID) {
        guard let data = try? TaskFile.encoder().encode(intent) else { return }
        try? AtomicFile.write(data, to: intentURL(for: id))
        writeProbe?(intent.state == .inFlight ? "intent.written" : "intent.cleared")
    }

    /// The call in flight, if one was.
    func loadIntent(_ id: TaskID) -> IntentFile? {
        guard let data = try? Data(contentsOf: intentURL(for: id)),
              let file = try? TaskFile.decoder().decode(IntentFile.self, from: data), file.state == .inFlight else { return nil }
        return file
    }

    /// Appends turns of a step conversation, each redacted by the credential filter.
    func appendConversation(_ lines: [JSON], for id: TaskID, step: Int) {
        guard !lines.isEmpty else { return }
        var data = Data()
        for line in lines {
            data.append(AuditLog.redacted(line).encoded())
            data.append(UInt8(ascii: "\n"))
        }
        try? AtomicFile.append(data, to: conversationURL(for: id, step: step))
    }

    /// Every line of a step's conversations, oldest first (audit and tests).
    func conversationLines(for id: TaskID, step: Int) -> [[String: JSON]] {
        guard let data = try? Data(contentsOf: conversationURL(for: id, step: step)) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { (try? JSON.parse(Data($0)))?.objectValue }
    }
}
