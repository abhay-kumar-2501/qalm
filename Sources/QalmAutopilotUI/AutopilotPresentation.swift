import Foundation
import QalmCore

// Pure presentation rules: what the plan card, the sheets and the Island show for a snapshot.
// Views and posts are built from these, so they can be tested without a screen.

/// The "skip the plan card" rule (10A.2): only for tasks that use direct APIs alone and ask for
/// no confirmation, and only when the setting is on.
public enum PlanApproval {
    public static func shouldSkipCard(plan: AutopilotPlan, setting: Bool) -> Bool {
        guard setting, !plan.steps.isEmpty, !plan.scope.maxEffect.needsConfirmation else { return false }
        return plan.steps.allSatisfy { $0.tier == .directAPI && !$0.asksConfirmation && !$0.effect.needsConfirmation }
    }
}

/// How one pending request is presented and answered (10A.4 `awaitingUser`, 10A.5).
public struct PendingPresentation: Equatable, Sendable {
    public enum Response: Equatable, Sendable {
        case answer(AutopilotAnswer)
        /// "Stop" cancels the task itself rather than answering.
        case stopTask
    }

    public var title: String
    public var primaryLabel: String
    public var primaryResponse: Response
    public var secondaryLabel: String
    public var secondaryResponse: Response
    /// Whether a text field is offered (a typed answer to a question).
    public var allowsText: Bool
    /// Candidates as buttons.
    public var choices: [String]
    /// Outward and irreversible confirmations: Return never confirms, ⌘Return does (the convention
    /// of `ConfirmationPresenting`).
    public var returnConfirms: Bool

    public static func make(for request: AutopilotPendingRequest) -> PendingPresentation {
        switch request.reason {
        case .confirmation:
            return PendingPresentation(title: "Confirm", primaryLabel: "Allow", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Decline", secondaryResponse: .answer(.decline),
                                       allowsText: false, choices: [], returnConfirms: false)
        case .question:
            return PendingPresentation(title: "Question", primaryLabel: "Send answer", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Skip", secondaryResponse: .answer(.decline),
                                       allowsText: true, choices: request.choices, returnConfirms: true)
        case .handover:
            return PendingPresentation(title: "This needs you", primaryLabel: "Continue", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Stop task", secondaryResponse: .stopTask,
                                       allowsText: false, choices: [], returnConfirms: true)
        case .outOfScope:
            return PendingPresentation(title: "Outside the plan", primaryLabel: "Allow once", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Stop", secondaryResponse: .stopTask,
                                       allowsText: false, choices: [], returnConfirms: false)
        case .budget:
            return PendingPresentation(title: "Budget reached", primaryLabel: "Continue for 10 more steps",
                                       primaryResponse: .answer(.approve), secondaryLabel: "Stop", secondaryResponse: .stopTask,
                                       allowsText: false, choices: [], returnConfirms: true)
        case .proposal:
            // A job, rule or skill to approve (r3, PRD D5): never on Return.
            return PendingPresentation(title: "Proposal", primaryLabel: "Approve", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Decline", secondaryResponse: .answer(.decline),
                                       allowsText: false, choices: [], returnConfirms: false)
        case .resume:
            return PendingPresentation(title: "Interrupted", primaryLabel: "Resume", primaryResponse: .answer(.approve),
                                       secondaryLabel: "Stop", secondaryResponse: .stopTask,
                                       allowsText: false, choices: [], returnConfirms: true)
        }
    }
}

/// What the task panel's sections hold (10A.2): running, queued (up to 5) and finished (last 50).
public struct TaskSections: Equatable, Sendable {
    public var running: [AutopilotTaskSnapshot]
    /// Waiting for you: a question, a confirmation or a plan to start.
    public var waiting: [AutopilotTaskSnapshot]
    public var queued: [AutopilotTaskSnapshot]
    public var finished: [AutopilotTaskSnapshot]

    public init(_ tasks: [AutopilotTaskSnapshot]) {
        func needsUser(_ state: AutopilotTaskState) -> Bool {
            if case .awaitingUser = state { true } else { state == .awaitingStart }
        }
        waiting = tasks.filter { needsUser($0.state) }
        running = tasks.filter { $0.state != .queued && !$0.state.isFinished && !needsUser($0.state) }
        queued = Array(tasks.filter { $0.state == .queued }.prefix(10))   // the engine's maxQueued; QalmAutopilot is not importable here
        finished = Array(tasks.filter { $0.state.isFinished }.prefix(50))
    }

    public var captions: [String] { ["\(running.count) running", "\(waiting.count) needs you", "\(queued.count) queued"] }
    public var isEmpty: Bool { running.isEmpty && waiting.isEmpty && queued.isEmpty && finished.isEmpty }
    public var all: [AutopilotTaskSnapshot] { running + waiting + queued + finished }
    /// The task that should be shown first: the one needing the user, else the running one.
    public var focus: AutopilotTaskSnapshot? { waiting.first ?? running.first }
}

/// The three Island activities of 6.4 for Autopilot, built from snapshots.
public enum AutopilotIslandContent {
    public static let runningID = "autopilot.running"
    public static let needsYouID = "autopilot.needsYou"
    public static let doneID = "autopilot.done"
    public static let planID = "autopilot.plan"

    /// What the Island's buttons do; the feature wires them to `context.autopilot`.
    public struct Handlers: Sendable {
        public var pauseOrResume: @MainActor @Sendable (TaskID) -> Void
        public var stop: @MainActor @Sendable (TaskID) -> Void
        public var answer: @MainActor @Sendable (AutopilotAnswer, TaskID) -> Void
        public var approvePlan: @MainActor @Sendable (TaskID) -> Void
        public var undo: @MainActor @Sendable (TaskID) -> Void
        public var open: @MainActor @Sendable (TaskID) -> Void
        public var stopAll: @MainActor @Sendable () -> Void
        public var pauseAll: @MainActor @Sendable () -> Void
        public var resumeAll: @MainActor @Sendable () -> Void

        public init(pauseOrResume: @escaping @MainActor @Sendable (TaskID) -> Void, stop: @escaping @MainActor @Sendable (TaskID) -> Void,
                    answer: @escaping @MainActor @Sendable (AutopilotAnswer, TaskID) -> Void,
                    approvePlan: @escaping @MainActor @Sendable (TaskID) -> Void, undo: @escaping @MainActor @Sendable (TaskID) -> Void,
                    open: @escaping @MainActor @Sendable (TaskID) -> Void,
                    stopAll: @escaping @MainActor @Sendable () -> Void = {}, pauseAll: @escaping @MainActor @Sendable () -> Void = {},
                    resumeAll: @escaping @MainActor @Sendable () -> Void = {}) {
            self.pauseOrResume = pauseOrResume
            self.stop = stop
            self.answer = answer
            self.approvePlan = approvePlan
            self.undo = undo
            self.open = open
            self.stopAll = stopAll
            self.pauseAll = pauseAll
            self.resumeAll = resumeAll
        }
    }

    static func shortInstruction(_ text: String, limit: Int = 80) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    /// `autopilot.running` (ongoing): glyph and `3/7`, then task, step, app, tier, elapsed, cost, Pause and Stop.
    @MainActor static func running(_ task: AutopilotTaskSnapshot, appName: (String) -> String, _ handlers: Handlers) -> Activity {
        let steps = task.plan?.steps.count ?? 0
        let paused = task.state == .paused
        var readout = "RUN"
        var progress: Double?
        if let current = task.currentStep, steps > 0 {
            readout = "\(current)/\(steps)"
            progress = min(1, Double(max(0, current - 1)) / Double(steps))
        } else if task.state == .planning { readout = "PLAN" }
        if paused { readout = "PAUSED" }
        let held = isHeld(task)
        if held { readout = "WAIT" }
        var rows: [(label: String, value: String)] = [("Task", shortInstruction(task.instruction))]
        if let activity = task.currentActivity { rows.append(("Step", activity)) }
        if let app = task.app { rows.append(("App", appName(app))) }
        if let tier = task.tier { rows.append(("Tier", tier.chip)) }
        rows.append(("Elapsed", AutopilotText.clock(task.elapsed)))
        rows.append(("Cost", AutopilotText.cost(task.costUSD)))
        let id = task.id
        return Activity(
            id: runningID, kind: .autopilot, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "airplane", tint: paused || held ? .muted : .accent, progress: progress),
            readout: .text(readout), title: paused ? "Paused" : (held ? AutopilotText.stateWords(task) : "Background tasks"), subtitle: shortInstruction(task.instruction), rows: rows,
            actions: [
                ActivityAction(id: "pause", title: paused ? "Resume" : "Pause", symbol: paused ? "play.fill" : "pause.fill") { handlers.pauseOrResume(id) },
                ActivityAction(id: "stop", title: "Stop", symbol: "stop.fill") { handlers.stop(id) },
                ActivityAction(id: "open", title: "Open", symbol: "rectangle.stack") { handlers.open(id) },
            ])
    }

    /// Several tasks at once (spec 4.5): "N tasks", the foreground step, up to three rows, Stop all, Pause all, Open.
    @MainActor static func runningMany(_ live: [AutopilotTaskSnapshot], _ handlers: Handlers) -> Activity {
        let front = live.first { $0.foreground } ?? live.first { $0.state == .running } ?? live[0]
        let others = live.filter { $0.id != front.id }
        let running = others.filter { $0.state == .running || $0.state == .planning }.count
        let paused = others.filter { $0.state == .paused }.count
        let held = others.filter { isHeld($0) || $0.state == .queued }
        var parts: [String] = running > 0 ? ["+\(running) more running"] : []
        if paused > 0 { parts.append("\(paused) paused") }
        if let one = held.first {
            parts.append(held.count == 1 ? "1 \(AutopilotText.stateWords(one).prefix(1).lowercased() + AutopilotText.stateWords(one).dropFirst())" : "\(held.count) waiting")
        }
        let placed = live.filter { $0.state != .queued }
        // Resume all when nothing is moving: every placed task is paused or held, and one is paused.
        let allPaused = placed.contains { $0.state == .paused } && placed.allSatisfy { $0.state == .paused || isHeld($0) }
        let steps = front.plan?.steps.count ?? 0
        let progress = front.currentStep.map { min(1, Double(max(0, $0 - 1)) / Double(max(1, steps))) }
        let id = front.id
        return Activity(
            id: runningID, kind: .autopilot, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "airplane", tint: live.contains { $0.state == .running || $0.state == .planning } ? .accent : .muted, progress: progress),
            readout: .text("\(live.count) tasks"), title: front.currentActivity ?? "Working", subtitle: parts.joined(separator: ", "),
            rows: ([front] + others).prefix(3).map { (shortInstruction($0.instruction, limit: 24), $0.state == .running ? ($0.currentActivity ?? "Running") : AutopilotText.stateWords($0)) },
            // Same slots as one task (Pause, Stop, Open), so a button never changes meaning under the pointer.
            actions: [
                allPaused ? ActivityAction(id: "pause", title: "Resume all", symbol: "play.fill") { handlers.resumeAll() }
                          : ActivityAction(id: "pause", title: "Pause all", symbol: "pause.fill") { handlers.pauseAll() },
                ActivityAction(id: "stop", title: "Stop all", symbol: "stop.fill") { handlers.stopAll() },
                ActivityAction(id: "open", title: "Open", symbol: "rectangle.stack") { handlers.open(id) },
            ])
    }

    /// Counts toward "several tasks": placed, held, asking, or queued.
    static func isLive(_ state: AutopilotTaskState) -> Bool {
        switch state {
        case .planning, .running, .paused, .waiting, .awaitingUser, .queued: true
        case .awaitingStart, .done: false
        }
    }

    static func isHeld(_ task: AutopilotTaskSnapshot) -> Bool { if case .waiting = task.state { true } else { false } }

    /// `autopilot.needsYou` (urgent, until answered): the exact content to approve, with the buttons.
    @MainActor static func needsYou(_ task: AutopilotTaskSnapshot, _ request: AutopilotPendingRequest, _ handlers: Handlers, more: Int = 0) -> Activity {
        let presentation = PendingPresentation.make(for: request)
        var rows: [(label: String, value: String)] = request.details.prefix(5).map { ("Will", $0) }
        if request.details.count > 5 { rows.append(("", "and \(request.details.count - 5) more in the task panel")) }
        for item in request.flaggedProvenance.prefix(3) { rows.append(("From content", item)) }
        if request.tainted { rows.append(("Note", "This task has read untrusted content")) }
        let id = task.id
        func perform(_ response: PendingPresentation.Response) -> @MainActor @Sendable () -> Void {
            switch response {
            case .answer(let answer): { handlers.answer(answer, id) }
            case .stopTask: { handlers.stop(id) }
            }
        }
        var actions: [ActivityAction] = []
        if request.reason == .question, !request.choices.isEmpty {
            for (index, choice) in request.choices.prefix(2).enumerated() {
                actions.append(ActivityAction(id: "choice\(index)", title: choice, symbol: "arrow.turn.down.right") { handlers.answer(.choice(choice), id) })
            }
        } else if request.reason != .question {
            actions.append(ActivityAction(id: "primary", title: presentation.primaryLabel, symbol: "checkmark", run: perform(presentation.primaryResponse)))
            actions.append(ActivityAction(id: "secondary", title: presentation.secondaryLabel, symbol: "xmark", run: perform(presentation.secondaryResponse)))
        }
        actions.append(ActivityAction(id: "open", title: "Open", symbol: "rectangle.stack") { handlers.open(id) })
        return Activity(
            id: needsYouID, kind: .autopilot, lifetime: .ongoing, urgency: .urgent,
            glyph: ActivityGlyph(symbol: "airplane", tint: .caution), readout: .text("NEED YOU"),
            title: request.prompt, subtitle: more > 0 ? "\(presentation.title) · +\(more) more waiting" : presentation.title, rows: rows, actions: actions)
    }

    /// The plan is ready and waits for Return: a quiet nudge, because the card never takes the key.
    @MainActor static func planReady(_ task: AutopilotTaskSnapshot, _ handlers: Handlers) -> Activity {
        let steps = task.plan?.steps.count ?? 0
        let id = task.id
        return Activity(
            id: planID, kind: .autopilot, lifetime: .ongoing, urgency: .urgent,
            glyph: ActivityGlyph(symbol: "airplane", tint: .caution), readout: .text("PLAN"),
            title: "Plan ready: \(ToolCountText.steps(steps))", subtitle: shortInstruction(task.instruction),
            rows: (task.plan?.steps.prefix(5).map { ("\($0.id)", $0.title) } ?? []),
            actions: [
                ActivityAction(id: "start", title: "Start", symbol: "play.fill") { handlers.approvePlan(id) },
                ActivityAction(id: "discard", title: "Discard", symbol: "xmark") { handlers.stop(id) },
                ActivityAction(id: "open", title: "Open", symbol: "rectangle.stack") { handlers.open(id) },
            ])
    }

    /// `autopilot.done` (transient, 8 s): what was done, links, Undo and Open log.
    @MainActor static func done(_ task: AutopilotTaskSnapshot, _ outcome: AutopilotOutcome, _ handlers: Handlers) -> Activity {
        let (symbol, tint, readout): (String, HUDTint, String) = switch outcome {
        case .succeeded: ("checkmark", .normal, "DONE")
        case .partial: ("checkmark", .caution, "PARTIAL")
        case .failed: ("xmark", .warning, "FAILED")
        case .stopped: ("stop.fill", .muted, "STOPPED")
        case .interrupted: ("exclamationmark.triangle", .caution, "CUT OFF")
        }
        var rows: [(label: String, value: String)] = []
        if let summary = task.summary { rows.append(("Result", shortInstruction(summary, limit: 140))) }
        for link in task.resultLinks.prefix(3) { rows.append(("Link", link.hasPrefix("/") ? AutopilotText.shortPath(URL(fileURLWithPath: link)) : link)) }
        rows.append(("Cost", AutopilotText.cost(task.costUSD)))
        let id = task.id
        var actions: [ActivityAction] = []
        if task.canUndo { actions.append(ActivityAction(id: "undo", title: "Undo", symbol: "arrow.uturn.backward") { handlers.undo(id) }) }
        actions.append(ActivityAction(id: "log", title: "Open log", symbol: "list.bullet.rectangle") { handlers.open(id) })
        return Activity(
            id: doneID, kind: .autopilot, lifetime: .transient(seconds: 8), urgency: .normal,
            glyph: ActivityGlyph(symbol: symbol, tint: tint), readout: .text(readout),
            title: AutopilotText.outcomeTitle(outcome), subtitle: shortInstruction(task.instruction), rows: rows, actions: actions)
    }
}

enum ToolCountText {
    static func steps(_ count: Int) -> String { "\(count) \(count == 1 ? "step" : "steps")" }
}
