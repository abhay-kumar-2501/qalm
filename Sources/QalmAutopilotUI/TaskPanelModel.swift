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
    public private(set) var entries: [TaskLogEntry] = []
    /// Edits to the instruction on a plan card, kept per task until it starts or is discarded.
    public var drafts: [TaskID: String] = [:]
    /// When the snapshots arrived: the panel adds the time since then to a running task's elapsed time.
    public private(set) var receivedAt = Date()

    @ObservationIgnored private let control: any AutopilotControlling
    @ObservationIgnored public let location: TaskLogLocation
    @ObservationIgnored private var logGeneration = 0
    @ObservationIgnored private var loggedKey: String?

    public init(control: any AutopilotControlling, location: TaskLogLocation = TaskLogLocation()) {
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
        let location = self.location
        let id = task.id
        Task {
            let loaded = await Task.detached(priority: .utility) { location.load(id) }.value
            await MainActor.run {
                guard generation == self.logGeneration else { return }
                self.entries = loaded
            }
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
    public func resume(_ id: TaskID) { control.resume(id) }
    public func undo(_ id: TaskID) { control.undo(id) }

    public func togglePause(_ id: TaskID) {
        switch tasks.first(where: { $0.id == id })?.state {
        case .running?: control.pause(id)
        case .paused?: control.resume(id)
        default: break
        }
    }

    public func answer(_ answer: AutopilotAnswer, for id: TaskID) { control.answer(answer, for: id) }

    public func respond(_ response: PendingPresentation.Response, to id: TaskID) {
        switch response {
        case .answer(let answer): control.answer(answer, for: id)
        case .stopTask: control.stop(id)
        }
    }

    // MARK: Export

    public func exportText(for id: TaskID) -> String? {
        guard let task = tasks.first(where: { $0.id == id }) else { return nil }
        let log = location.load(id)
        return TaskLogExporter.markdown(snapshot: task, entries: log)
    }
}
