import Foundation
import QalmCore
import Synchronization

/// The IDs of tasks that are queued or running, readable from any thread, so log housekeeping
/// off the main actor never touches a live task's folder.
final class LiveTaskIDs: Sendable {
    private let ids = Mutex<Set<String>>([])

    func insert(_ id: TaskID) { ids.withLock { _ = $0.insert(id.rawValue) } }
    func remove(_ id: TaskID) { ids.withLock { _ = $0.remove(id.rawValue) } }
    func contains(_ name: String) -> Bool { ids.withLock { $0.contains(name) } }
    var all: Set<String> { ids.withLock { $0 } }
}

/// Audit-log housekeeping (10A.5 Audit: kept `autopilot.log.retentionDays` days or
/// `autopilot.log.maxMB` MB, whichever comes first; old logs go to the Trash).
extension AutopilotEngine {
    /// The retention from Settings, clamped to the ranges the pane offers.
    var logRetention: AuditStore.Retention {
        AuditStore.Retention(days: env.settings.get(.autopilotLogRetentionDays).clamped(to: AutopilotSettingRanges.logRetentionDays),
                             megabytes: env.settings.get(.autopilotLogMaxMegabytes).clamped(to: AutopilotSettingRanges.logMaxMegabytes))
    }

    /// At engine start: v3 tasks that were running when qalm last quit or crashed become
    /// interrupted and offer Resume (PRD 4.9 rule 1, the V2-SPEC 10A.4 amendment: nothing resumes
    /// by itself); v2 logs without an end are marked interrupted (history only); then logs past
    /// the retention are pruned. File reads off the main actor.
    @discardableResult
    public func startHousekeeping() -> Task<[String], Never> {
        lastRestore = Task { @MainActor [weak self] in await self?.restoreInterrupted() ?? [] }
        return pruneLogs(markingInterrupted: true)
    }

    /// Moves logs past the retention to the Trash, off the main actor. Never a queued or running
    /// task's folder. Runs at engine start and after each task ends. Returns what it trashed.
    @discardableResult
    func pruneLogs(markingInterrupted: Bool = false) -> Task<[String], Never> {
        let store = env.auditStore
        let live = liveTasks
        let keep = live.all
        let now = env.now()
        let retention = logRetention
        let log = env.log
        let task = Task.detached(priority: .utility) {
            if markingInterrupted {
                let marked = store.markUnfinishedAsInterrupted(now: now, isLive: { live.contains($0) })
                if !marked.isEmpty { log.info("Marked \(marked.count) unfinished task(s) interrupted", category: "autopilot") }
            }
            let trashed = store.prune(now: now, keep: keep, retention: retention, isLive: { live.contains($0) })
            if !trashed.isEmpty { log.info("Moved \(trashed.count) old Autopilot task log(s) to the Trash", category: "autopilot") }
            return trashed
        }
        lastPruning = task
        return task
    }
}
