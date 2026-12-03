import Foundation
import QalmCore

/// Several tasks at once (Phase 4 §4.1–4.7): slots through `TaskScheduler`, step and call leases
/// through `ResourceLocks`, governor holds, steering and Stop all. A task never waits while it
/// holds a lease; every wait is a parked continuation a grant resumes with true, Stop or Pause with false.
extension AutopilotEngine {
    static let handBackNote = "Operator note: another task used %@ in the meantime; re-read before acting."

    var maxSlots: Int { env.settings.get(.autopilotParallelMaxTasks).clamped(to: AutopilotSettingRanges.parallelTasks) }
    var slots: Int { min(maxSlots, env.governor?.limit?.slots ?? maxSlots) }

    /// Starts planning (up to 3 at once; with one slot only when nothing is active, as before) and
    /// gives free slots to approved tasks in scheduler order.
    func pump() {
        guard records.contains(where: { !$0.state.isFinished }) else { return uninstallLifecycle() }
        installLifecycle()
        while let next = records.first(where: { $0.state == .queued }),
              maxSlots > 1 ? records.count(where: { $0.isActive && !$0.approved }) < 3 : !records.contains(where: \.isActive) {
            start(next)
        }
        func candidate(_ r: TaskRecord) -> TaskScheduler.Candidate {
            .init(id: r.id, profile: TaskScheduler.profile(r.plan?.budgetProfile), unattended: r.submission.entry == .job,
                  queuedAt: r.slotSince ?? env.now())
        }
        let waiting = records.filter { $0.slotSince != nil && !$0.pauseRequested && !$0.stopped }.map(candidate)
        let running = records.filter { slotted.contains($0.id) }.map(candidate)
        for id in TaskScheduler().next(queued: waiting, running: running, slots: slots, now: env.now()) {
            slotted.insert(id)
            record(id)?.slotSince = nil
            parked.removeValue(forKey: id)?.resume(returning: true)
        }
    }

    /// Waits for a slot. False when the task stopped.
    func takeSlot(_ r: TaskRecord, hold: AutopilotHoldReason = .resourceBusy, detail: String = "a free slot") async -> Bool {
        while !r.stopped {
            await holdIfPaused(r)
            if !slotted.contains(r.id) && r.slotSince == nil { r.slotSince = env.now() }
            pump()
            if slotted.contains(r.id) {
                if r.state != .running { setActive(r) }
                return !r.stopped
            }
            await park(r, hold, detail)
        }
        return false
    }

    /// Before a step: over the governor's slots, the excess (unattended first, then newest) gives
    /// its slot back and waits; then the step's leases. False when the task stopped.
    func enterStep(_ r: TaskRecord, _ index: Int) async -> Bool {
        let newest = records.filter { slotted.contains($0.id) }.reversed()
        let order = newest.filter { $0.submission.entry == .job } + newest.filter { $0.submission.entry != .job }
        if order.prefix(max(0, slotted.count - slots)).contains(where: { $0 === r }) {
            let limit = env.governor?.limit
            slotted.remove(r.id)
            r.log.write("governor_hold", ["detail": .string(limit?.detail ?? "fewer slots")])
            guard await takeSlot(r, hold: limit?.reason ?? .resourceBusy, detail: limit?.detail ?? "a free slot") else { return false }
        }
        let step = r.planned[index].step
        let mode: LeaseMode = step.effect == .read ? .shared : .exclusive
        var keys: [ResourceKey: LeaseMode] = [:]
        if let app = step.app { keys[.app(app)] = mode }
        if let site = step.site { keys[.site(site)] = mode }
        if keys.isEmpty { for f in r.plan?.scope.folders ?? [] { keys[.folder(f.standardizedFileURL.path)] = mode } }
        r.stepKeys = keys
        return await acquire(r, keys)
    }

    /// Takes `wants` all at once, waiting (holding nothing) while another task has them.
    func acquire(_ r: TaskRecord, _ wants: [ResourceKey: LeaseMode]) async -> Bool {
        while !r.stopped {
            await holdIfPaused(r)
            guard !wants.isEmpty, !r.stopped, case .busy(let key) = locks.tryAcquire(wants, for: r.id) else { return !r.stopped }
            locks.enqueue(wants, for: r.id)
            if await park(r, .resourceBusy, describe(key)) {
                setActive(r)
                return true
            }
        }
        return false
    }

    @discardableResult private func park(_ r: TaskRecord, _ hold: AutopilotHoldReason, _ detail: String) async -> Bool {
        stopActiveClock(r)
        r.snapshot.holdDetail = detail
        setState(r, .waiting(hold))
        defer { r.snapshot.holdDetail = nil }
        return await withCheckedContinuation { c in
            if r.stopped { c.resume(returning: false) } else { parked[r.id] = c }
        }
    }

    func describe(_ key: ResourceKey) -> String {
        switch key {
        case .app(let id): appName(id)
        case .site(let s): s
        case .folder(let p): (p as NSString).lastPathComponent
        case .ax: "the screen"
        case .pasteboard: "the clipboard"
        }
    }

    func releaseLeases(_ r: TaskRecord, keys: Set<ResourceKey>? = nil) {
        for id in locks.release(r.id, keys: keys) { parked.removeValue(forKey: id)?.resume(returning: true) }
    }

    /// Cancels a parked wait (Pause, Stop).
    func unpark(_ r: TaskRecord) {
        locks.cancel(r.id)
        parked.removeValue(forKey: r.id)?.resume(returning: false)
    }

    /// Pause, a long question, Stop: the leases go back. Returns the grant count when it held any.
    @discardableResult func yieldLeases(_ r: TaskRecord) -> Int? {
        unpark(r)
        let mark = locks.held[r.id] == nil ? nil : locks.grants
        releaseLeases(r)
        return mark
    }

    /// Takes the step's leases back. True when another task was granted a lease meanwhile: the
    /// step is then told to re-read before acting.
    func retakeLeases(_ r: TaskRecord, since mark: Int) async -> Bool {
        guard await acquire(r, r.stepKeys), locks.grants > mark + 1, let convo = r.conversation else { return false }
        let note = String(format: Self.handBackNote, r.stepKeys.keys.sorted().map(describe).joined(separator: ", "))
        r.log.write("hand_back_note")
        if convo.messages.last?["role"]?.stringValue == "user" {
            convo.messages.append(MessagesRequest.systemMessage(note))
        } else {
            convo.pendingNote = [convo.pendingNote, note].compactMap { $0 }.joined(separator: "\n")
        }
        return true
    }

    /// A question open 120 s gives the step's leases back; the answer takes them again.
    func armLeaseYield(_ r: TaskRecord) {
        guard locks.held[r.id] != nil else { return }
        let timer = env.timer
        r.askTimer = Task { @MainActor [weak self] in
            guard (try? await timer(.seconds(120))) != nil, let self, r.waiter != nil else { return }
            r.yieldMark = self.yieldLeases(r)
        }
    }

    /// Finished: the slot and the leases go back, waits end.
    func leave(_ r: TaskRecord) {
        slotted.remove(r.id)
        r.slotSince = nil
        r.askTimer?.cancel()
        yieldLeases(r)
    }

    enum CallLease { case held(Set<ResourceKey>), halt, notRun(String) }

    /// Just before a call: `ax` for AX and vision tools, `pasteboard` for a tool writing it, an app
    /// the step did not declare. A busy late lease is never awaited while holding: the step's
    /// leases go back, the task queues for the union, and the call does not run.
    func takeCallLeases(_ r: TaskRecord, _ ready: ReadyCall) async -> CallLease {
        var wants: [ResourceKey: LeaseMode] = [:]
        if ready.tool.tier == .accessibility || ready.tool.tier == .vision { wants[.ax] = .exclusive }
        if ready.call.name.contains("clipboard") { wants[.pasteboard] = .exclusive }
        for app in ready.apps where r.stepKeys[.app(app)] == nil { wants[.app(app)] = ready.effect == .read ? .shared : .exclusive }
        guard !ready.simulate, !wants.isEmpty, locks.tryAcquire(wants, for: r.id) != .granted else { return .held(Set(wants.keys)) }
        let names = wants.keys.sorted().map(describe).joined(separator: ", ")
        r.log.write("late_lease", ["tool": .string(ready.call.name), "busy": .string(names)])
        releaseLeases(r)
        guard await acquire(r, r.stepKeys.merging(wants) { a, _ in a }) else { return .halt }
        releaseLeases(r, keys: Set(wants.keys))
        return .notRun("Not run: \(names) was in use by another task. " + String(format: Self.handBackNote, names) + " Then call again.")
    }

    // MARK: - Steer and Stop all

    public func steer(_ id: TaskID, text: String) {
        guard let r = record(id), !r.state.isFinished, !text.isEmpty else { return }
        foremost = id
        r.log.write("steer", ["text": .string(text)])
        if r.state == .awaitingStart { return revisePlan(id, instruction: r.snapshot.instruction + "\n" + text) }
        if r.approved {
            r.steerText = [r.steerText, text].compactMap { $0 }.joined(separator: "\n")
        } else {
            r.taint.trust(text)
            r.snapshot.instruction += "\n" + text
        }
        publish()
    }

    /// At an action boundary: re-plans from the verified steps with the user's revision (one of the
    /// task's re-plans); a plan that needs more access asks first (`replan`).
    func applySteer(_ r: TaskRecord, _ convo: StepConversation) async -> StepConversation.End? {
        guard let text = r.steerText else { return nil }
        r.steerText = nil
        let before = r.snapshot.instruction
        r.taint.trust(text)
        r.snapshot.instruction += "\n\nRevision from the user: " + text
        switch await replan(r, FailureRecord(failureClass: .actorRequest, step: convo.stepID, stepTitle: r.planned[convo.index].step.title,
                                             detail: "The user changed the task: \(text)")) {
        case .halt: return .halt
        case .accepted: return .replanned
        case .kept, .failed:
            r.snapshot.instruction = before
            r.log.write("steer_not_applied")
            return nil
        }
    }

    /// Every unfinished task is `stopped` in one synchronous pass, publishing once.
    public func stopAll() {
        let started = env.now()
        let live = records.filter { !$0.state.isFinished }
        for r in live {
            r.stopped = true
            r.runner?.cancel()
        }
        locks.releaseAll()
        publishHeld = true
        for r in live { finalize(r, .stopped, summary: "Stopped by you (Stop all).", pumpNext: false) }
        publishHeld = false
        let ms = env.now().timeIntervalSince(started) * 1000
        for r in live { r.log.write("stop_latency", ["ms": .double(ms), "all": true]) }
        publish()
        pump()
    }

    /// Queue positions, and the task shown first: the one asking, else the last started or
    /// steered, else the oldest running.
    func decorate(_ list: [AutopilotTaskSnapshot]) -> [AutopilotTaskSnapshot] {
        let order = records.filter { $0.state == .queued || $0.slotSince != nil }.map(\.id)
        let live = list.filter { !$0.state.isFinished && $0.state != .queued }
        let front = live.first { $0.pending != nil }?.id ?? live.first { $0.id == foremost }?.id ?? live.first?.id
        return list.map { s in
            var s = s
            s.queuePosition = order.firstIndex(of: s.id).map { $0 + 1 }
            s.foreground = s.id == front
            return s
        }
    }
}
