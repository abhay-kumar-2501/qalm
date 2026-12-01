import Foundation
import QalmCore

/// Decides, for every snapshot update, what the user sees: Island posts, the plan card, the
/// request sheet and the auto-approval of plans. It owns no windows; the feature gives it
/// closures, so the whole decision table runs in tests.
@MainActor final class AutopilotSurfaces {
    struct Actions {
        var showPlanCard: (TaskID) -> Void
        var hidePlanCard: () -> Void
        var showRequest: (TaskID, String) -> Void
        var hideRequest: () -> Void
        var approvePlan: (TaskID) -> Void
    }

    private let activities: any ActivityPosting
    private let actions: Actions
    private let handlers: AutopilotIslandContent.Handlers
    private let skipPlanCard: () -> Bool
    private let showDoneCard: () -> Bool
    private let taskPanelIsOpen: () -> Bool
    private let appName: (String) -> String

    private var lastStates: [TaskID: AutopilotTaskState] = [:]
    private var autoApproved: Set<TaskID> = []
    /// Tasks this session started: their first snapshot may already be `done` (Autopilot off).
    private var submitted: Set<TaskID> = []
    private var posted: Set<String> = []

    init(activities: any ActivityPosting, actions: Actions, handlers: AutopilotIslandContent.Handlers,
         skipPlanCard: @escaping () -> Bool, showDoneCard: @escaping () -> Bool, taskPanelIsOpen: @escaping () -> Bool,
         appName: @escaping (String) -> String) {
        self.activities = activities
        self.actions = actions
        self.handlers = handlers
        self.skipPlanCard = skipPlanCard
        self.showDoneCard = showDoneCard
        self.taskPanelIsOpen = taskPanelIsOpen
        self.appName = appName
    }

    func didSubmit(_ id: TaskID) { submitted.insert(id) }

    func sync(_ tasks: [AutopilotTaskSnapshot]) {
        syncIsland(tasks)
        syncSheets(tasks)
        syncDone(tasks)
        lastStates = Dictionary(tasks.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
        let ids = Set(tasks.map(\.id))
        autoApproved.formIntersection(ids)
        submitted.formIntersection(ids)
    }

    /// Ends every post and hides every sheet (the feature is stopping).
    func clear() {
        for id in posted { activities.end(id: id) }
        posted = []
        actions.hidePlanCard()
        actions.hideRequest()
        lastStates = [:]
        autoApproved = []
        submitted = []
    }

    // MARK: Island

    private func put(_ activity: Activity) {
        activities.post(activity)
        posted.insert(activity.id)
    }

    private func drop(_ id: String) {
        guard posted.remove(id) != nil else { return }
        activities.end(id: id)
    }

    private func syncIsland(_ tasks: [AutopilotTaskSnapshot]) {
        let waiting = tasks.first { if case .awaitingUser = $0.state { $0.pending != nil } else { false } }
        let planReady = tasks.first { $0.state == .awaitingStart && $0.plan != nil }
        let running = tasks.first { $0.state == .planning || $0.state == .running || $0.state == .paused }
        if let waiting, let pending = waiting.pending {
            put(AutopilotIslandContent.needsYou(waiting, pending, handlers))
        } else {
            drop(AutopilotIslandContent.needsYouID)
        }
        if let planReady, !willAutoApprove(planReady) {
            put(AutopilotIslandContent.planReady(planReady, handlers))
        } else {
            drop(AutopilotIslandContent.planID)
        }
        if let running {
            put(AutopilotIslandContent.running(running, appName: appName, handlers))
        } else {
            drop(AutopilotIslandContent.runningID)
        }
    }

    private func syncDone(_ tasks: [AutopilotTaskSnapshot]) {
        guard showDoneCard() else { return }
        for task in tasks {
            guard case .done(let outcome) = task.state else { continue }
            let wasLive = lastStates[task.id].map { !$0.isFinished } ?? submitted.contains(task.id)
            guard wasLive else { continue }
            put(AutopilotIslandContent.done(task, outcome, handlers))
            submitted.remove(task.id)
            break
        }
    }

    // MARK: Sheets and auto-approval

    private func willAutoApprove(_ task: AutopilotTaskSnapshot) -> Bool {
        guard let plan = task.plan else { return false }
        return PlanApproval.shouldSkipCard(plan: plan, setting: skipPlanCard())
    }

    private func syncSheets(_ tasks: [AutopilotTaskSnapshot]) {
        if let task = tasks.first(where: { $0.state == .awaitingStart && $0.plan != nil }) {
            if willAutoApprove(task) {
                actions.hidePlanCard()
                if autoApproved.insert(task.id).inserted { actions.approvePlan(task.id) }
            } else if taskPanelIsOpen() {
                actions.hidePlanCard()      // the panel shows the plan itself
            } else {
                actions.showPlanCard(task.id)
            }
        } else {
            actions.hidePlanCard()
        }
        if let task = tasks.first(where: { if case .awaitingUser = $0.state { $0.pending != nil } else { false } }), let pending = task.pending {
            if taskPanelIsOpen() { actions.hideRequest() } else { actions.showRequest(task.id, pending.id) }
        } else {
            actions.hideRequest()
        }
    }
}
