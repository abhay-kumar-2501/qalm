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
    private let notifier: (any AutopilotNotifying)?
    private let islandIsOn: () -> Bool
    private let idleSeconds: () -> TimeInterval?
    /// The Mac was held for heat or memory and the user was told; cleared when the hold ends.
    private var heldTold = false
    /// One one-shot, only while a question waits and the user is present; no timer otherwise.
    private let wake: @Sendable (Duration) async throws -> Void
    private var wakeTask: Task<Void, Never>?
    private var latest: [AutopilotTaskSnapshot] = []
    /// Requests already notified, so one is never notified twice.
    private var toldRequests: Set<String> = []

    /// FIFO by first appearance (request IDs, plan-ready task IDs): the head stays until answered or stopped.
    private var requestQueue: [String] = []
    private var planQueue: [String] = []

    private var lastStates: [TaskID: AutopilotTaskState] = [:]
    private var autoApproved: Set<TaskID> = []
    /// Tasks this session started: their first snapshot may already be `done` (Autopilot off).
    private var submitted: Set<TaskID> = []
    private var posted: Set<String> = []
    /// Finished tasks the user has not seen yet; the notice counts them all. Reset when the panel opens.
    private var undelivered = 0

    init(activities: any ActivityPosting, actions: Actions, handlers: AutopilotIslandContent.Handlers,
         skipPlanCard: @escaping () -> Bool, showDoneCard: @escaping () -> Bool, taskPanelIsOpen: @escaping () -> Bool,
         appName: @escaping (String) -> String, notifier: (any AutopilotNotifying)? = nil, islandIsOn: @escaping () -> Bool = { true },
         idleSeconds: @escaping () -> TimeInterval? = { nil },
         wake: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.activities = activities
        self.actions = actions
        self.handlers = handlers
        self.skipPlanCard = skipPlanCard
        self.showDoneCard = showDoneCard
        self.taskPanelIsOpen = taskPanelIsOpen
        self.appName = appName
        self.notifier = notifier
        self.islandIsOn = islandIsOn
        self.idleSeconds = idleSeconds
        self.wake = wake
    }

    func didSubmit(_ id: TaskID) { submitted.insert(id) }

    /// The task panel opened: what it shows no longer needs a notice.
    func panelOpened() {
        undelivered = 0
        notifier?.clear(AutopilotNotice.allCases)
    }

    func sync(_ tasks: [AutopilotTaskSnapshot]) {
        let before = requestQueue
        latest = tasks
        Self.fifo(&requestQueue, tasks.compactMap { if case .awaitingUser = $0.state { $0.pending?.id } else { nil } })
        Self.fifo(&planQueue, tasks.filter { $0.state == .awaitingStart && $0.plan != nil }.map(\.id.rawValue))
        syncIsland(tasks)
        syncSheets(tasks)
        syncDone(tasks)
        if !before.isEmpty && requestQueue.isEmpty { notifier?.clear([.needsYou]) }
        notify(tasks)
        lastStates = Dictionary(tasks.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
        let ids = Set(tasks.map(\.id))
        autoApproved.formIntersection(ids)
        submitted.formIntersection(ids)
    }

    /// Ends every post and hides every sheet (the feature is stopping).
    func clear() {
        wakeTask?.cancel()
        wakeTask = nil
        for id in posted { activities.end(id: id) }
        posted = []
        actions.hidePlanCard()
        actions.hideRequest()
        lastStates = [:]
        requestQueue = []
        planQueue = []
        autoApproved = []
        submitted = []
    }

    private static func fifo(_ queue: inout [String], _ keys: [String]) {
        queue = queue.filter(keys.contains) + keys.filter { !queue.contains($0) }
    }

    private func head(_ tasks: [AutopilotTaskSnapshot], planFor: Bool) -> AutopilotTaskSnapshot? {
        planFor ? planQueue.compactMap { key in tasks.first { $0.id.rawValue == key } }.first { !willAutoApprove($0) }
                : requestQueue.first.flatMap { key in tasks.first { $0.pending?.id == key } }
    }

    // MARK: Notifications (only with the Island off and the panel closed)

    private func notify(_ tasks: [AutopilotTaskSnapshot]) {
        // Only the critical holds; serious heat or memory warnings stay `.thermal` and just slow tasks down. Tracked on every sync so it re-arms.
        let hot = tasks.contains { $0.state == .waiting(.critical) }
        toldRequests.formIntersection(requestQueue)
        let wasTold = heldTold
        heldTold = hot
        // Away: the Island is off, or the user has not touched the Mac for two minutes (idle, or locked).
        let idle = idleSeconds()
        guard let notifier, !islandIsOn() || (idle ?? 0) >= 120, !taskPanelIsOpen() else {
            // Present with a question nobody was told about: look again when the user would count as idle.
            let waiting = notifier != nil && islandIsOn() && !taskPanelIsOpen() && !toldRequests.isSuperset(of: requestQueue)
            rearm(waiting ? idle.map { max(1, 120 - $0) } : nil)
            return
        }
        rearm(nil)
        if hot && !wasTold { notifier.post(.paused, count: 1) }
        // Once per request, whenever the user is first away with it open: a question asked while they were
        // present is notified when they go idle, with no timer (read on each sync).
        if !toldRequests.isSuperset(of: requestQueue) {
            notifier.post(.needsYou, count: requestQueue.count)
            toldRequests.formUnion(requestQueue)
        }
        let finished = tasks.filter {
            guard case .done(let outcome) = $0.state, outcome != .stopped else { return false }
            return lastStates[$0.id].map { !$0.isFinished } ?? false
        }.count
        undelivered += finished
        if finished > 0 { notifier.post(.finished, count: undelivered) }
    }

    private func rearm(_ seconds: TimeInterval?) {
        wakeTask?.cancel()
        wakeTask = nil
        guard let seconds else { return }
        wakeTask = Task { [weak self, wake] in
            do { try await wake(.seconds(seconds)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.wakeTask = nil
            self.notify(self.latest)
        }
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
        let waiting = head(tasks, planFor: false)
        let planReady = head(tasks, planFor: true)
        let running = tasks.first { $0.state == .planning || $0.state == .running || $0.state == .paused || AutopilotIslandContent.isHeld($0) }
        // Every task that holds or waits for a place, so a question being asked or answered never flips the payload.
        let live = tasks.filter { AutopilotIslandContent.isLive($0.state) }
        if let waiting, let pending = waiting.pending {
            put(AutopilotIslandContent.needsYou(waiting, pending, handlers, more: requestQueue.count - 1))
        } else {
            drop(AutopilotIslandContent.needsYouID)
        }
        if let planReady {
            put(AutopilotIslandContent.planReady(planReady, handlers))
        } else {
            drop(AutopilotIslandContent.planID)
        }
        if live.count > 1 {
            put(AutopilotIslandContent.runningMany(live, handlers))
        } else if let running {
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
        for task in tasks where task.state == .awaitingStart && willAutoApprove(task) {
            if autoApproved.insert(task.id).inserted { actions.approvePlan(task.id) }
        }
        if let task = head(tasks, planFor: true) {
            if taskPanelIsOpen() {
                actions.hidePlanCard()      // the panel shows the plan itself
            } else {
                actions.showPlanCard(task.id)
            }
        } else {
            actions.hidePlanCard()
        }
        if let task = head(tasks, planFor: false), let pending = task.pending {
            if taskPanelIsOpen() { actions.hideRequest() } else { actions.showRequest(task.id, pending.id) }
        } else {
            actions.hideRequest()
        }
    }
}
