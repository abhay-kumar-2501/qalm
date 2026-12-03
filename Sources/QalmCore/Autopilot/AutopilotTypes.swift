import Foundation

// Autopilot contracts, spec section 3.8 (behaviour in 10A). The engine (F, QalmAutopilot),
// the tools (G, QalmAutopilotTools) and the UI (G, QalmAutopilotUI) meet only through
// these types. Frozen once merged; revised explicitly as contract r3 (Autopilot v3 PRD 12.1,
// recorded in docs/V2-SPEC.md "v3 Core contract changes (Autopilot r3)"). The r3 types live in
// AutopilotContractR3.swift.

/// Identifies one Autopilot task.
public struct TaskID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// A new random ID.
    public init() { self.rawValue = UUID().uuidString }
    public var description: String { rawValue }
}

/// Effect class of a tool call (10A.5). Ordered from least to most consequential; `blocked` is
/// never executed. A class may be raised for a call (from its input, or by the AX classifier),
/// never lowered.
public enum ToolEffect: String, Sendable, Codable, CaseIterable, Comparable {
    case read
    case localReversible
    case destructive
    case outward
    case settings
    case blocked

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: ToolEffect, rhs: ToolEffect) -> Bool { lhs.rank < rhs.rank }

    /// destructive, outward and settings need the user's confirmation every time.
    public var needsConfirmation: Bool { self == .destructive || self == .outward || self == .settings }
}

/// Execution tier (10A.3). `Comparable` compares raw values (kept for v2 callers); ladder
/// preference (PRD D1: native, AX, web, vision, isolated) is `ladderRank` (r3).
public enum AutopilotTier: Int, Sendable, Codable, CaseIterable, Comparable {
    case directAPI = 1        // `API` chip
    case accessibility = 2    // `AX`
    case vision = 3           // `VISION`
    case web = 4              // `WEB`: the qalm-owned web runtime (r3)
    case isolated = 5         // `VM`: the opt-in isolated mode (r3)
    // Foreground takeover (10A.8) is deliberately absent.

    public static func < (lhs: AutopilotTier, rhs: AutopilotTier) -> Bool { lhs.rawValue < rhs.rawValue }

    public var chip: String {
        switch self {
        case .directAPI: "API"
        case .accessibility: "AX"
        case .vision: "VISION"
        case .web: "WEB"
        case .isolated: "VM"
        }
    }

    /// Position on the execution ladder, lower preferred (PRD D1): native 1, accessibility 2,
    /// web 3, vision 4, isolated 5.
    public var ladderRank: Int {
        switch self {
        case .directAPI: 1
        case .accessibility: 2
        case .web: 3
        case .vision: 4
        case .isolated: 5
        }
    }

    /// The r3 surface this tier runs on.
    public var surface: ToolSurface {
        switch self {
        case .directAPI: .native
        case .accessibility: .ax
        case .vision: .vision
        case .web: .web
        case .isolated: .isolated
        }
    }
}

// MARK: - Tools

/// What a tool returns. External text is marked untrusted with its source, and the engine wraps
/// it as `{"untrusted": true, "source": ..., "content": ...}` before the model sees it (10A.5).
public struct AutopilotToolOutput: Sendable, Equatable {
    /// The result for the model: JSON text, plain text, or an error message when `isError`.
    public var content: String
    /// True when `content` carries text read from files, mail, pages, AX trees or screenshots.
    public var untrusted: Bool
    /// Where untrusted content came from ("mail: Re: invoice", "file: ~/Downloads/a.pdf").
    public var source: String?
    public var isError: Bool
    /// Paths, URLs or IDs of what the call produced, for the result card's links.
    public var resultLinks: [String]
    /// Values a post-condition can check (identifiers, paths, sizes, hashes); never sent to the
    /// model (r3).
    public var evidence: [String: JSON]
    /// Taint labels this output carries (r3, PRD 8.5).
    public var taint: Set<TaintLabel>

    public init(content: String, untrusted: Bool = false, source: String? = nil, isError: Bool = false,
                resultLinks: [String] = [], evidence: [String: JSON] = [:], taint: Set<TaintLabel> = []) {
        self.content = content
        self.untrusted = untrusted
        self.source = source
        self.isError = isError
        self.resultLinks = resultLinks
        self.evidence = evidence
        self.taint = taint
    }

    public static func error(_ message: String) -> AutopilotToolOutput { AutopilotToolOutput(content: message, isError: true) }
}

/// One reversible change, recorded by a tool so the task's Undo can put it back (10A.5 Files).
public enum UndoEntry: Sendable, Equatable, Codable {
    case moved(from: URL, to: URL)
    case renamed(from: URL, to: URL)
    case created(URL)                                  // undo moves it to the Trash, never deletes
    case createdEvent(identifier: String)              // EventKit event
    case createdReminder(identifier: String)
    case createdReminderList(identifier: String)
    case createdNote(identifier: String)
    case createdDraft(identifier: String)              // Mail draft
    case other(description: String, payload: String)   // tool-specific; the tool's own undo handles it
    // r3 (PRD 6.6): transactional per-task undo.
    case modifiedFile(original: URL, backup: URL)      // undo puts the backup back
    case modifiedEvent(identifier: String, before: Data)
    case mailMoved(messageID: String, from: String)    // `from`: the mailbox it came from
    case mailFlagged(messageID: String, before: Data)
    case createdContact(identifier: String)
    case downloaded(URL)                               // undo moves it to the Trash
    case wroteMemory(path: String, before: Data?)      // nil: the memory file was new
    case createdJob(identifier: String)
}

/// The task's undo journal, owned by the engine (F) and written by tools (G).
public protocol UndoJournaling: Sendable {
    func record(_ entry: UndoEntry)
    /// Write-ahead (r3, PRD 4.9, 6.6): records `entry` as pending before `effect` runs, then marks
    /// it applied; an effect that throws leaves it abandoned. A crash between the two leaves a
    /// pending entry the engine reconciles against the disk at resume. Default: runs `effect`,
    /// then `record(entry)`.
    func journaled<T>(_ entry: UndoEntry, _ effect: () throws -> T) rethrows -> T
    /// The same for an effect that awaits (a child process). Default: runs `effect`, then
    /// `record(entry)`.
    func journaledAsync<T>(_ entry: UndoEntry, _ effect: () async throws -> T) async rethrows -> T
    /// Write-ahead for a move to the Trash, whose destination is known only afterwards: the
    /// original path is recorded as pending first (with the Trash folder, when known), then the
    /// URL `effect` returns is recorded as `.moved(from: original, to:)` when applied. Default:
    /// runs `effect`, then records the move.
    func journaledTrash(_ original: URL, trashDirectory: URL?, _ effect: () throws -> URL) rethrows -> URL
}

public extension UndoJournaling {
    func journaled<T>(_ entry: UndoEntry, _ effect: () throws -> T) rethrows -> T {
        let result = try effect()
        record(entry)
        return result
    }

    func journaledAsync<T>(_ entry: UndoEntry, _ effect: () async throws -> T) async rethrows -> T {
        let result = try await effect()
        record(entry)
        return result
    }

    func journaledTrash(_ original: URL, trashDirectory: URL?, _ effect: () throws -> URL) rethrows -> URL {
        let destination = try effect()
        record(.moved(from: original, to: destination))
        return destination
    }
}

/// What the plan the user approved allows (10A.5 scope lock). Tools check paths against
/// `allowedRoots` themselves; the engine checks apps and the effect ceiling before a call.
public struct AutopilotScope: Sendable, Equatable {
    /// Bundle IDs the plan touches.
    public var apps: Set<String>
    /// Folders the plan touches, each inside `allowedRoots`.
    public var folders: [URL]
    /// The highest effect class the plan approved.
    public var maxEffect: ToolEffect
    /// Settings' allowed roots (default Desktop, Documents, Downloads).
    public var allowedRoots: [URL]
    /// Registrable domains the plan may visit (r3; empty until the web runtime exists).
    public var sites: Set<String>
    /// What plan pinning froze (r3, PRD 8.4); nil for v2 plans.
    public var commitments: PlanCommitments?

    public init(apps: Set<String> = [], folders: [URL] = [], maxEffect: ToolEffect = .read, allowedRoots: [URL] = [],
                sites: Set<String> = [], commitments: PlanCommitments? = nil) {
        self.apps = apps
        self.folders = folders
        self.maxEffect = maxEffect
        self.allowedRoots = allowedRoots
        self.sites = sites
        self.commitments = commitments
    }

    /// True when `url` is inside one of the allowed roots, is not hidden and is not in `~/Library`,
    /// `.ssh` or an app bundle (10A.5 Files). Symlinks are resolved first.
    public func allows(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let components = path.split(separator: "/")
        if components.contains(where: { $0.hasPrefix(".") }) { return false }
        if components.contains(where: { $0.hasSuffix(".app") || $0 == "Library" }) { return false }
        return allowedRoots.contains { root in
            let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
            return path == rootPath || path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        }
    }
}

/// The app that was frontmost when the task was typed: what "this document" and "this window"
/// mean (10A.3 `frontmost_document`). Never qalm itself.
public struct AutopilotTaskOrigin: Sendable, Equatable, Codable {
    public var pid: Int32
    public var bundleID: String?

    public init(pid: Int32, bundleID: String? = nil) {
        self.pid = pid
        self.bundleID = bundleID
    }
}

/// What a tool gets for one call besides its input.
public struct AutopilotToolCallContext: Sendable {
    public let taskID: TaskID
    public let scope: AutopilotScope
    public let journal: any UndoJournaling
    /// The app the task was typed in front of, when the submitter knew it.
    public let originApp: AutopilotTaskOrigin?
    /// Read access to the blackboard values the step declared (r3, PRD 4.4); empty until the
    /// planner split lands.
    public let blackboard: [String: JSON]
    /// True when the call must only describe what it would do (r3, PRD 8.10).
    public let isDryRun: Bool
    /// The standing grant that let this call run without asking, if any (r3, PRD 8.2).
    public let grantUsed: AutonomyGrant?
    /// The task's own folder, where a tool keeps backups before it overwrites a file (PRD 5.4);
    /// nil when the caller has none (r3, phase 2b).
    public let taskFolder: URL?

    public init(taskID: TaskID, scope: AutopilotScope, journal: any UndoJournaling, originApp: AutopilotTaskOrigin? = nil,
                blackboard: [String: JSON] = [:], isDryRun: Bool = false, grantUsed: AutonomyGrant? = nil,
                taskFolder: URL? = nil) {
        self.taskFolder = taskFolder
        self.taskID = taskID
        self.scope = scope
        self.journal = journal
        self.originApp = originApp
        self.blackboard = blackboard
        self.isDryRun = isDryRun
        self.grantUsed = grantUsed
    }
}

/// A tier 1 tool (G) or a tier 2/3 tool (F), offered to the model by the engine.
///
/// `inputSchema` is a strict JSON schema (`additionalProperties: false`, every property in
/// `required`); the tool list is sent in a fixed order. `effect` is fixed in code; the model has
/// no say in it. `effect(for:)` may raise it for a particular input (a bulk move of more than
/// 50 items asks first), never lower it: the engine uses the higher of the two.
public protocol AutopilotTool: Sendable {
    var name: String { get }
    var description: String { get }
    var inputSchema: JSON { get }
    var tier: AutopilotTier { get }
    var effect: ToolEffect { get }
    /// The class for this call: at least `effect`. Default: `effect`.
    func effect(for input: JSON) -> ToolEffect
    /// One sentence in plain words for the plan card, the log and confirmations ("Move 14 files
    /// from Desktop to Desktop/Screenshots/2026-11"). Changes nothing.
    func describe(input: JSON) -> String
    /// The exact content a confirmation shows for this call, one line each (10A.5: destructive and
    /// outward confirmations show exactly what will happen or be sent): every recipient, the
    /// subject and full body of a draft, each source and destination of a move, the input of a
    /// Shortcut. Changes nothing. Default: `[describe(input:)]`.
    func previewLines(input: JSON) -> [String]
    /// Runs the call. Never throws: failures are `AutopilotToolOutput.error`. Must honour task
    /// cancellation promptly (Stop: under 500 ms).
    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput

    // r3 metadata (PRD 5.1). Every member has a default, so v2 tools compile unchanged.

    /// The surface the tool acts on. Default: derived from `tier`.
    var surface: ToolSurface { get }
    /// The finer class grants attach to ("send.email"). Default: nil.
    func actionClass(for input: JSON) -> ActionClass?
    /// The machine-checkable check the engine runs after a successful call, built from the
    /// input and the output's `evidence`. Default: nil (no deterministic check).
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition?
    /// Default: `.nonIdempotent` for outward, `.checkable` otherwise.
    var idempotency: ToolIdempotency { get }
    /// Default: `effect == .read`.
    var parallelSafe: Bool { get }
    /// What the call would do now, changing nothing (PRD 8.10). Default: `describe(input:)`.
    func dryRun(input: JSON) -> String
    /// Post-condition kinds (`Postcondition.kind`) the tool can produce. Default: empty.
    var supportedPostconditions: Set<String> { get }
}

public extension AutopilotTool {
    func effect(for input: JSON) -> ToolEffect { effect }
    func describe(input: JSON) -> String { name }
    func previewLines(input: JSON) -> [String] { [describe(input: input)] }

    var surface: ToolSurface { tier.surface }
    func actionClass(for input: JSON) -> ActionClass? { nil }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? { nil }
    var idempotency: ToolIdempotency { effect == .outward ? .nonIdempotent : .checkable }
    var parallelSafe: Bool { effect == .read }
    func dryRun(input: JSON) -> String { describe(input: input) }
    var supportedPostconditions: Set<String> { [] }

    /// The definition sent to the Messages API: name, description, strict input schema.
    var definition: JSON {
        ["name": .string(name), "description": .string(description), "input_schema": inputSchema, "strict": true]
    }
}

/// Through this `QalmAutopilotTools` hands its tools to the engine (`context.autopilotTools`).
@MainActor public protocol AutopilotToolRegistering: AnyObject {
    /// Registering a name again replaces the earlier tool.
    func register(_ tool: any AutopilotTool)
    func unregister(name: String)
    func tool(named name: String) -> (any AutopilotTool)?
    /// In registration order: the fixed order the engine sends them in.
    var tools: [any AutopilotTool] { get }
    /// Post-condition evaluators a tools target contributes for kinds only it can read (an
    /// EventKit store, Mail). An evaluator replaces earlier ones that share a kind (r3).
    func registerEvaluator(_ evaluator: any PostconditionEvaluating)
    var evaluators: [any PostconditionEvaluating] { get }
    /// The user's contacts as a trusted store (PRD 8.4, 8.5): the tools target registers it, so
    /// the engine can tell an address the user knows from one read in untrusted content (r3).
    func registerTrustedDirectory(_ directory: any TrustedDirectory)
    var trustedDirectory: (any TrustedDirectory)? { get }
}

public extension AutopilotToolRegistering {
    func registerEvaluator(_ evaluator: any PostconditionEvaluating) {}
    var evaluators: [any PostconditionEvaluating] { [] }
    func registerTrustedDirectory(_ directory: any TrustedDirectory) {}
    var trustedDirectory: (any TrustedDirectory)? { nil }
}

/// Core's tool registry. The engine reads it; the tools target fills it in its `start()`.
@MainActor public final class AutopilotToolRegistry: AutopilotToolRegistering {
    private var byName: [String: any AutopilotTool] = [:]
    private var order: [String] = []

    public init() {}

    public func register(_ tool: any AutopilotTool) {
        if byName[tool.name] == nil { order.append(tool.name) }
        byName[tool.name] = tool
    }

    public func unregister(name: String) {
        guard byName.removeValue(forKey: name) != nil else { return }
        order.removeAll { $0 == name }
    }

    public func tool(named name: String) -> (any AutopilotTool)? { byName[name] }

    public var tools: [any AutopilotTool] { order.compactMap { byName[$0] } }

    private var evaluatorList: [any PostconditionEvaluating] = []

    public func registerEvaluator(_ evaluator: any PostconditionEvaluating) {
        evaluatorList.removeAll { !$0.kinds.isDisjoint(with: evaluator.kinds) }
        evaluatorList.append(evaluator)
    }

    public var evaluators: [any PostconditionEvaluating] { evaluatorList }

    private var directory: (any TrustedDirectory)?

    public func registerTrustedDirectory(_ directory: any TrustedDirectory) { self.directory = directory }

    public var trustedDirectory: (any TrustedDirectory)? { directory }
}

// MARK: - Task state, for the UI and the Island

/// One step of the plan (10A.4: at most 12).
public struct AutopilotPlanStep: Sendable, Equatable, Identifiable {
    public var id: Int                       // 1-based position
    public var title: String
    public var app: String?                  // bundle ID, nil for none
    public var tier: AutopilotTier
    public var effect: ToolEffect            // expected class
    public var asksConfirmation: Bool
    // r3 (PRD 4.3).
    public var surface: ToolSurface
    public var actionClass: ActionClass?
    /// 1-based ids of the steps this one needs.
    public var dependsOn: [Int]
    public var postcondition: Postcondition?
    public var status: StepStatus
    /// Registrable domain for web steps.
    public var site: String?

    public init(id: Int, title: String, app: String? = nil, tier: AutopilotTier = .directAPI,
                effect: ToolEffect = .read, asksConfirmation: Bool = false, surface: ToolSurface? = nil,
                actionClass: ActionClass? = nil, dependsOn: [Int] = [], postcondition: Postcondition? = nil,
                status: StepStatus = .pending, site: String? = nil) {
        self.id = id
        self.title = title
        self.app = app
        self.tier = tier
        self.effect = effect
        self.asksConfirmation = asksConfirmation
        self.surface = surface ?? tier.surface
        self.actionClass = actionClass
        self.dependsOn = dependsOn
        self.postcondition = postcondition
        self.status = status
        self.site = site
    }
}

/// Where a plan step stands (r3).
public enum StepStatus: String, Sendable, Equatable, Codable, CaseIterable {
    case pending, running, verified, failed, skipped
}

public struct AutopilotPlan: Sendable, Equatable {
    public static let maxSteps = 12
    public var steps: [AutopilotPlanStep]
    /// The scope approving this plan fixes.
    public var scope: AutopilotScope
    // r3 (PRD 4.3, 8.4).
    public var assumptions: [String]
    public var commitments: PlanCommitments?
    /// Budget profile name ("quick", "standard", "long").
    public var budgetProfile: String
    /// 0 for the first plan; each re-plan adds one.
    public var revision: Int

    public init(steps: [AutopilotPlanStep], scope: AutopilotScope, assumptions: [String] = [],
                commitments: PlanCommitments? = nil, budgetProfile: String = "standard", revision: Int = 0) {
        self.steps = steps
        self.scope = scope
        self.assumptions = assumptions
        self.commitments = commitments
        self.budgetProfile = budgetProfile
        self.revision = revision
    }
}

/// Why a task waits for the user (10A.4 `awaitingUser`).
public enum AutopilotWaitReason: String, Sendable, Equatable, CaseIterable {
    case confirmation, question, handover, outOfScope, budget
    /// A job, rule or skill proposal awaiting approval (r3, PRD D5).
    case proposal
    /// An interrupted task offering Resume (r3, PRD 4.9).
    case resume
}

/// Why a task holds without it being the user's to answer (r3): before r3 these were folded
/// into `paused`, which the UI could not explain.
public enum AutopilotHoldReason: String, Sendable, Equatable, Codable, CaseIterable {
    case courtesy, locked, thermal, battery, offline, resourceBusy, rateLimited
}

/// How a finished task ended.
public enum AutopilotOutcome: String, Sendable, Equatable, CaseIterable {
    case succeeded, partial, failed, stopped, interrupted
}

/// `queued → planning → awaitingStart → running ⇄ paused → done`, with `awaitingUser` reachable
/// from `running` (10A.4).
public enum AutopilotTaskState: Sendable, Equatable {
    case queued
    case planning
    case awaitingStart
    case running
    case paused
    case awaitingUser(AutopilotWaitReason)
    /// Holding for a reason that is not the user's to answer (r3).
    case waiting(AutopilotHoldReason)
    case done(AutopilotOutcome)

    public var isFinished: Bool { if case .done = self { true } else { false } }
}

/// What the task is asking the user. Shown on the Island (`autopilot.needsYou`) and in the panel.
public struct AutopilotPendingRequest: Sendable, Equatable, Identifiable {
    public var id: String
    public var reason: AutopilotWaitReason
    /// The question or the action needing confirmation, in plain words.
    public var prompt: String
    /// Exactly what will happen or be sent (10A.5): recipients, paths, text.
    public var details: [String]
    /// For questions with candidates: the choices, shown as buttons.
    public var choices: [String]
    /// The task has read untrusted content before this request (10A.5 taint).
    public var tainted: Bool
    /// Items that came from untrusted content rather than the instruction, shown in amber.
    public var flaggedProvenance: [String]
    /// JPEG of the window crop with the element outlined, for AX confirmations.
    public var screenshot: Data?
    // r3 (PRD 8.2, 8.5, 6.3).
    public var actionClass: ActionClass?
    public var suggestedGrant: AutonomyGrant?
    public var taint: Set<TaintLabel>
    public var requestKind: AutopilotRequestKind

    public init(id: String = UUID().uuidString, reason: AutopilotWaitReason, prompt: String, details: [String] = [],
                choices: [String] = [], tainted: Bool = false, flaggedProvenance: [String] = [], screenshot: Data? = nil,
                actionClass: ActionClass? = nil, suggestedGrant: AutonomyGrant? = nil, taint: Set<TaintLabel> = [],
                requestKind: AutopilotRequestKind? = nil) {
        self.id = id
        self.reason = reason
        self.prompt = prompt
        self.details = details
        self.choices = choices
        self.tainted = tainted
        self.flaggedProvenance = flaggedProvenance
        self.screenshot = screenshot
        self.actionClass = actionClass
        self.suggestedGrant = suggestedGrant
        self.taint = taint
        self.requestKind = requestKind ?? AutopilotRequestKind(reason)
    }
}

/// The user's answer to a pending request.
public enum AutopilotAnswer: Sendable, Equatable {
    case approve                 // confirm, Allow once, Continue after a hand-over, Continue for 10 more steps
    case decline                 // decline this action; the task goes on or asks again
    case choice(String)          // one of `choices`
    case text(String)            // a typed answer
    case rememberAndApprove      // approve and remember (a named place)
    /// Approve and remember the grant the user edited (r3, PRD 8.2).
    case grant(AutonomyGrant)

    /// True for every answer that approves outright (approve, remember, a grant).
    public var approves: Bool {
        switch self {
        case .approve, .rememberAndApprove, .grant: true
        case .decline, .choice, .text: false
        }
    }
}

/// Plain values describing one task, so the UI and the Island never touch engine internals.
public struct AutopilotTaskSnapshot: Sendable, Equatable, Identifiable {
    public var id: TaskID
    public var instruction: String
    public var state: AutopilotTaskState
    public var plan: AutopilotPlan?
    /// 1-based index into `plan.steps` of the step running now.
    public var currentStep: Int?
    /// The current step in words ("Moving 14 screenshots").
    public var currentActivity: String?
    public var tier: AutopilotTier?
    /// Bundle ID of the app the current step acts on.
    public var app: String?
    public var startedAt: Date?
    /// Active time; waiting for the user does not count (10A.4 budgets).
    public var elapsed: TimeInterval
    /// Cost so far in US dollars, from `usage` and the price table.
    public var costUSD: Double
    public var usage: Usage
    public var toolRounds: Int
    public var pending: AutopilotPendingRequest?
    /// Final summary for the result card.
    public var summary: String?
    public var resultLinks: [String]
    /// True when an undo journal with entries exists.
    public var canUndo: Bool
    // r3 (PRD 3, 4.9, 9.5).
    public var entry: AutopilotSubmission.Entry
    public var surface: ToolSurface?
    public var receipt: AutopilotReceipt?
    public var canResume: Bool
    public var jobID: String?
    /// Share of input tokens read from the prompt cache on act turns after the first.
    public var cacheHitRate: Double?
    /// The autonomy level this task runs at (PRD 8.1): the plan card's override, else the global
    /// setting. Nil until the engine sets it.
    public var autonomy: AutonomyLevel?
    // Phase 4a: why a `waiting` task holds, in words ("Mail", "battery under 20%"); its place in
    // the queue (1-based); the one task the Island shows first.
    public var holdDetail: String?
    public var queuePosition: Int?
    public var foreground: Bool

    public init(id: TaskID, instruction: String, state: AutopilotTaskState = .queued, plan: AutopilotPlan? = nil,
                currentStep: Int? = nil, currentActivity: String? = nil, tier: AutopilotTier? = nil, app: String? = nil,
                startedAt: Date? = nil, elapsed: TimeInterval = 0, costUSD: Double = 0, usage: Usage = Usage(),
                toolRounds: Int = 0, pending: AutopilotPendingRequest? = nil, summary: String? = nil,
                resultLinks: [String] = [], canUndo: Bool = false, entry: AutopilotSubmission.Entry = .commandBar,
                surface: ToolSurface? = nil, receipt: AutopilotReceipt? = nil, canResume: Bool = false,
                jobID: String? = nil, cacheHitRate: Double? = nil, autonomy: AutonomyLevel? = nil,
                holdDetail: String? = nil, queuePosition: Int? = nil, foreground: Bool = false) {
        self.id = id
        self.instruction = instruction
        self.state = state
        self.plan = plan
        self.currentStep = currentStep
        self.currentActivity = currentActivity
        self.tier = tier
        self.app = app
        self.startedAt = startedAt
        self.elapsed = elapsed
        self.costUSD = costUSD
        self.usage = usage
        self.toolRounds = toolRounds
        self.pending = pending
        self.summary = summary
        self.resultLinks = resultLinks
        self.canUndo = canUndo
        self.entry = entry
        self.surface = surface
        self.receipt = receipt
        self.canResume = canResume
        self.jobID = jobID
        self.cacheHitRate = cacheHitRate
        self.autonomy = autonomy
        self.holdDetail = holdDetail
        self.queuePosition = queuePosition
        self.foreground = foreground
    }
}

// MARK: - Control

/// `context.autopilot`: the only way the UI target, the Island and the `autopilot.runSaved` verb
/// reach the engine.
@MainActor public protocol AutopilotControlling: AnyObject {
    /// Queues a task from a typed instruction (or a saved task's text). Planning starts when it
    /// is the task's turn; the plan then waits in `awaitingStart` for `approvePlan`.
    func submit(instruction: String) -> TaskID
    /// The same, recording the app that was frontmost when the task was typed; the engine passes
    /// it to every tool call (`AutopilotToolCallContext.originApp`). Default (protocol
    /// extension): forwards to `submit(instruction:)`.
    func submit(instruction: String, originApp: AutopilotTaskOrigin?) -> TaskID
    /// Starts the task with its current plan; fixes the scope.
    func approvePlan(_ id: TaskID)
    /// Re-plans with an edited instruction ("…but only PNGs"); back to `planning`.
    func revisePlan(_ id: TaskID, instruction: String)
    /// Finishes the tool call in flight, then holds.
    func pause(_ id: TaskID)
    func resume(_ id: TaskID)
    /// Cancels at once; no further tool call starts. Also discards a plan awaiting start.
    func stop(_ id: TaskID)
    func answer(_ answer: AutopilotAnswer, for id: TaskID)
    /// Undoes the task's journal, newest entry first.
    func undo(_ id: TaskID)
    /// Running, then queued (up to 5), then finished (last 50), newest first within each group.
    /// The step log of a task (running or finished, while its log is kept), oldest first. Reads
    /// files off the main actor. Default (protocol extension): empty.
    func stepLog(for id: TaskID) async -> [AutopilotStepLogEntry]
    var tasks: [AutopilotTaskSnapshot] { get }
    func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken

    // r3 (PRD 12.1). Defaults in the extension below.

    /// Queues a structured submission. Default: forwards to `submit(instruction:originApp:)`.
    func submit(_ submission: AutopilotSubmission) -> TaskID
    /// Resumes an interrupted task from its first unverified step. Default: no-op.
    func resumeInterrupted(_ id: TaskID)
    /// The user takes over the step in flight. Default: no-op.
    func takeOver(_ id: TaskID)
    /// The user hands the step back. Default: no-op.
    func handBack(_ id: TaskID)
    /// Stops every running and queued task. Default: no-op.
    func stopAll()
    /// Approved recurring jobs. Default: empty.
    var jobs: [AutopilotJobSummary] { get }
    /// The receipt of a finished task. Default: nil.
    func receipt(for id: TaskID) async -> AutopilotReceipt?

    // Phase 2a (PRD 8.1, 8.2, 9.9). Only the UI calls these, on the user's clicks: no tool and no
    // model output reaches them, so the model can never create or change a grant.

    /// The standing grants, newest first. Default: empty.
    var grants: [AutonomyGrant] { get }
    /// Adds or replaces (same id) a grant. Returns nil on success, else why it was refused (a
    /// class that is never grantable, a denied target). Default: refuses.
    @discardableResult func saveGrant(_ grant: AutonomyGrant) -> String?
    /// Removes a grant. Default: no-op.
    func revokeGrant(id: String)
    /// Overrides the autonomy level of one task (the plan card). Default: no-op.
    func setAutonomy(_ level: AutonomyLevel, for id: TaskID)
    /// Phase 4a: the user's new words for one task; it re-plans from its verified steps at the next
    /// action boundary. Default: no-op.
    func steer(_ id: TaskID, text: String)
}

public extension AutopilotControlling {
    func submit(_ submission: AutopilotSubmission) -> TaskID {
        submit(instruction: submission.instruction, originApp: submission.originApp)
    }
    func resumeInterrupted(_ id: TaskID) {}
    func takeOver(_ id: TaskID) {}
    func handBack(_ id: TaskID) {}
    func stopAll() {}
    var jobs: [AutopilotJobSummary] { [] }
    func receipt(for id: TaskID) async -> AutopilotReceipt? { nil }
    var grants: [AutonomyGrant] { [] }
    @discardableResult func saveGrant(_ grant: AutonomyGrant) -> String? { "Autopilot is off." }
    func revokeGrant(id: String) {}
    func setAutonomy(_ level: AutonomyLevel, for id: TaskID) {}
    func steer(_ id: TaskID, text: String) {}
}

/// Default while Autopilot is off or not installed: submitting yields a task that ends at once
/// as failed with an explanation; nothing runs, no observer, no network.
@MainActor public final class NoAutopilot: AutopilotControlling {
    public private(set) var tasks: [AutopilotTaskSnapshot] = []
    private let observers = ObserverList<([AutopilotTaskSnapshot]) -> Void>()

    public init() {}

    public func submit(instruction: String) -> TaskID {
        let id = TaskID()
        tasks.insert(AutopilotTaskSnapshot(id: id, instruction: instruction, state: .done(.failed),
                                           summary: "Autopilot is off. Switch it on in Settings > Autopilot."), at: 0)
        tasks = Array(tasks.prefix(50))
        observers.all.forEach { $0(tasks) }
        return id
    }

    public func approvePlan(_ id: TaskID) {}
    public func revisePlan(_ id: TaskID, instruction: String) {}
    public func pause(_ id: TaskID) {}
    public func resume(_ id: TaskID) {}
    public func stop(_ id: TaskID) {}
    public func answer(_ answer: AutopilotAnswer, for id: TaskID) {}
    public func undo(_ id: TaskID) {}

    public func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken {
        observers.add(onChange)
    }
}
