import Foundation

// Autopilot contracts, spec section 3.8 (behaviour in 10A). The engine (F, QalmAutopilot),
// the tools (G, QalmAutopilotTools) and the UI (G, QalmAutopilotUI) meet only through
// these types. Frozen once merged.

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

/// Execution tier (10A.3). Lower is preferred.
public enum AutopilotTier: Int, Sendable, Codable, CaseIterable, Comparable {
    case directAPI = 1        // `API` chip
    case accessibility = 2    // `AX`
    case vision = 3           // `VISION`
    // 4 (foreground takeover) is later (10A.8) and deliberately absent.

    public static func < (lhs: AutopilotTier, rhs: AutopilotTier) -> Bool { lhs.rawValue < rhs.rawValue }

    public var chip: String {
        switch self {
        case .directAPI: "API"
        case .accessibility: "AX"
        case .vision: "VISION"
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

    public init(content: String, untrusted: Bool = false, source: String? = nil, isError: Bool = false,
                resultLinks: [String] = []) {
        self.content = content
        self.untrusted = untrusted
        self.source = source
        self.isError = isError
        self.resultLinks = resultLinks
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
}

/// The task's undo journal, owned by the engine (F) and written by tools (G).
public protocol UndoJournaling: Sendable {
    func record(_ entry: UndoEntry)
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

    public init(apps: Set<String> = [], folders: [URL] = [], maxEffect: ToolEffect = .read, allowedRoots: [URL] = []) {
        self.apps = apps
        self.folders = folders
        self.maxEffect = maxEffect
        self.allowedRoots = allowedRoots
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

    public init(taskID: TaskID, scope: AutopilotScope, journal: any UndoJournaling, originApp: AutopilotTaskOrigin? = nil) {
        self.taskID = taskID
        self.scope = scope
        self.journal = journal
        self.originApp = originApp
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
}

public extension AutopilotTool {
    func effect(for input: JSON) -> ToolEffect { effect }
    func describe(input: JSON) -> String { name }
    func previewLines(input: JSON) -> [String] { [describe(input: input)] }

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

    public init(id: Int, title: String, app: String? = nil, tier: AutopilotTier = .directAPI,
                effect: ToolEffect = .read, asksConfirmation: Bool = false) {
        self.id = id
        self.title = title
        self.app = app
        self.tier = tier
        self.effect = effect
        self.asksConfirmation = asksConfirmation
    }
}

public struct AutopilotPlan: Sendable, Equatable {
    public static let maxSteps = 12
    public var steps: [AutopilotPlanStep]
    /// The scope approving this plan fixes.
    public var scope: AutopilotScope

    public init(steps: [AutopilotPlanStep], scope: AutopilotScope) {
        self.steps = steps
        self.scope = scope
    }
}

/// Why a task waits for the user (10A.4 `awaitingUser`).
public enum AutopilotWaitReason: String, Sendable, Equatable, CaseIterable {
    case confirmation, question, handover, outOfScope, budget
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

    public init(id: String = UUID().uuidString, reason: AutopilotWaitReason, prompt: String, details: [String] = [],
                choices: [String] = [], tainted: Bool = false, flaggedProvenance: [String] = [], screenshot: Data? = nil) {
        self.id = id
        self.reason = reason
        self.prompt = prompt
        self.details = details
        self.choices = choices
        self.tainted = tainted
        self.flaggedProvenance = flaggedProvenance
        self.screenshot = screenshot
    }
}

/// The user's answer to a pending request.
public enum AutopilotAnswer: Sendable, Equatable {
    case approve                 // confirm, Allow once, Continue after a hand-over, Continue for 10 more steps
    case decline                 // decline this action; the task goes on or asks again
    case choice(String)          // one of `choices`
    case text(String)            // a typed answer
    case rememberAndApprove      // approve and remember (a named place)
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

    public init(id: TaskID, instruction: String, state: AutopilotTaskState = .queued, plan: AutopilotPlan? = nil,
                currentStep: Int? = nil, currentActivity: String? = nil, tier: AutopilotTier? = nil, app: String? = nil,
                startedAt: Date? = nil, elapsed: TimeInterval = 0, costUSD: Double = 0, usage: Usage = Usage(),
                toolRounds: Int = 0, pending: AutopilotPendingRequest? = nil, summary: String? = nil,
                resultLinks: [String] = [], canUndo: Bool = false) {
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
