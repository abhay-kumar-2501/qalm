import AppKit
import Foundation
import Observation
import QalmCore

/// State behind every Autopilot surface (task panel, plan card, request sheet): the snapshots the
/// engine publishes, the selection, the step log of the selected task and the user's actions. It
/// reaches the engine only through `AutopilotControlling` (spec 3.8).
@MainActor @Observable public final class TaskPanelModel {
    public private(set) var tasks: [AutopilotTaskSnapshot] = []
    public var selectedID: TaskID?
    /// A text field in the panel has focus: Space must stay a space.
    public var isTyping = false
    public private(set) var entries: [AutopilotStepLogEntry] = []
    /// Edits to the instruction on a plan card, kept per task until it starts or is discarded.
    public var drafts: [TaskID: String] = [:]
    /// When the snapshots arrived: the panel adds the time since then to a running task's elapsed time.
    public private(set) var receivedAt = Date()

    @ObservationIgnored private let control: any AutopilotControlling
    @ObservationIgnored public let location: TaskLogLocation
    @ObservationIgnored private var logGeneration = 0
    @ObservationIgnored private var loggedKey: String?

    public init(control: any AutopilotControlling, location: TaskLogLocation) {
        self.control = control
        self.location = location
        apply(control.tasks)
    }

    public var sections: TaskSections { TaskSections(tasks) }

    public var selected: AutopilotTaskSnapshot? {
        guard let selectedID else { return nil }
        return tasks.first { $0.id == selectedID }
    }

    /// The task the keyboard acts on: the selected one, else the one that needs attention.
    public var target: AutopilotTaskSnapshot? { selected ?? sections.focus }

    // MARK: Snapshots

    public func apply(_ snapshots: [AutopilotTaskSnapshot]) {
        tasks = snapshots
        receivedAt = Date()
        let ids = Set(snapshots.map(\.id))
        drafts = drafts.filter { ids.contains($0.key) }
        if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        if selectedID == nil { selectedID = sections.focus?.id ?? sections.all.first?.id }
        reloadLogIfNeeded()
    }

    public func select(_ id: TaskID?) {
        selectedID = id
        loggedKey = nil
        reloadLogIfNeeded()
    }

    /// Reloads the log when the selected task moved on (a new round, a new state) or was just selected.
    private func reloadLogIfNeeded() {
        guard let task = selected else { entries = []; loggedKey = nil; return }
        let key = "\(task.id.rawValue)|\(task.toolRounds)|\(AutopilotText.stateTitle(task.state))|\(task.pending?.id ?? "")"
        guard key != loggedKey else { return }
        loggedKey = key
        logGeneration += 1
        let generation = logGeneration
        let id = task.id
        let control = self.control
        Task {
            let loaded = await control.stepLog(for: id)
            guard generation == self.logGeneration else { return }
            self.entries = loaded
        }
    }

    // MARK: Actions

    public func start(_ id: TaskID) {
        if let text = drafts[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           text != tasks.first(where: { $0.id == id })?.instruction {
            drafts[id] = nil
            control.revisePlan(id, instruction: text)
        } else {
            drafts[id] = nil
            control.approvePlan(id)
        }
    }

    public func revise(_ id: TaskID, instruction: String) {
        drafts[id] = nil
        control.revisePlan(id, instruction: instruction)
    }

    /// Esc on a plan card, and Stop everywhere: `stop` also discards a plan awaiting start.
    public func stop(_ id: TaskID) { drafts[id] = nil; control.stop(id) }
    public func pause(_ id: TaskID) { control.pause(id) }
    /// One line typed in a task's row: the user's words, re-planned from the verified steps.
    public func steer(_ id: TaskID, text: String) { control.steer(id, text: text) }
    public func stopAll() { control.stopAll() }
    public func resumeAll() { for task in tasks where task.state == .paused { control.resume(task.id) } }
    public func pauseAll() {
        for task in tasks where task.state == .running || task.state == .planning || AutopilotIslandContent.isHeld(task) { control.pause(task.id) }
    }
    public func resume(_ id: TaskID) { control.resume(id) }
    public func undo(_ id: TaskID) { control.undo(id) }
    /// Resume for a task a quit or crash cut off (PRD 4.9).
    public func resumeInterrupted(_ id: TaskID) { control.resumeInterrupted(id) }

    public func togglePause(_ id: TaskID) {
        switch tasks.first(where: { $0.id == id })?.state {
        case .running?, .waiting?: control.pause(id)
        case .paused?: control.resume(id)
        default: break
        }
    }

    public func setAutonomy(_ level: AutonomyLevel, for id: TaskID) { control.setAutonomy(level, for: id) }

    public func answer(_ answer: AutopilotAnswer, for id: TaskID) { control.answer(answer, for: id) }

    public func respond(_ response: PendingPresentation.Response, to id: TaskID) {
        switch response {
        case .answer(let answer): control.answer(answer, for: id)
        case .stopTask: control.stop(id)
        }
    }

    // MARK: Export

    public func exportText(for id: TaskID) async -> String? {
        guard let task = tasks.first(where: { $0.id == id }) else { return nil }
        let log = await control.stepLog(for: id)
        return TaskLogExporter.markdown(snapshot: task, entries: log)
    }
}
