import Foundation
import QalmCore

/// Several tasks at once (§4.1–4.7); only `ax`/`pasteboard` (last in key order) are awaited while holding.
extension AutopilotEngine {
    static let handBackNote = "Operator note: another task used %@ in the meantime; re-read before acting."
    var maxSlots: Int { env.settings.get(.autopilotParallelMaxTasks).clamped(to: AutopilotSettingRanges.parallelTasks) }
    var slots: Int { min(maxSlots, env.governor?.limit?.slots ?? maxSlots) }
    /// Starts planning (up to 3; with one slot only when idle, as before), then grants free slots.
    func pump() {
        guard records.contains(where: { !$0.state.isFinished }) else { return uninstallLifecycle() }
        installLifecycle()
        guard !suspendedForLock else { return }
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
    func takeSlot(_ r: TaskRecord, hold: AutopilotHoldReason = .resourceBusy, detail: String = "a free slot") async -> Bool {
        while !r.stopped {
            await holdIfPaused(r)
            if !slotted.contains(r.id) && r.slotSince == nil { r.slotSince = env.now() }
            pump()
            if slotted.contains(r.id) {
                if r.state != .running { setActive(r) }
                return !r.stopped
            }
            let limit = slots == 0 ? env.governor?.limit : nil  // critical: say why, not "a free slot"
            await park(r, limit?.reason ?? hold, limit?.detail ?? detail)
        }
        return false
    }
    /// Before a step: the excess (unattended, newest, never paused) waits; at 0 slots all but API steps.
    func enterStep(_ r: TaskRecord, _ index: Int) async -> Bool {
        let step = r.planned[index].step
        let newest = records.filter { slotted.contains($0.id) && !$0.pauseRequested }.reversed()
        let order = newest.filter { $0.submission.entry == .job } + newest.filter { $0.submission.entry != .job }
        if slots == 0 ? step.tier != .directAPI : order.prefix(max(0, order.count - slots)).contains(where: { $0 === r }) {
            let limit = env.governor?.limit
            slotted.remove(r.id)
            r.log.write("governor_hold", ["detail": .string(limit?.detail ?? "fewer slots")])
            guard await takeSlot(r, hold: limit?.reason ?? .resourceBusy, detail: limit?.detail ?? "a free slot") else { return false }
        }
        if let front = env.frontmostApp(), !records.contains(where: { !$0.state.isFinished && $0.plan?.scope.apps.contains(front) == true }),
           !locks.held.values.contains(where: { $0[.app(front)] != nil }) { r.userApp = front }  // never an app a task drives
        let mode: LeaseMode = step.effect == .read ? .shared : .exclusive
        var keys: [ResourceKey: LeaseMode] = [:]
        if let app = step.app { keys[.app(app)] = mode }
        if let site = step.site { keys[.site(site)] = mode }
        if mode == .exclusive { for path in Self.writePaths(step.postcondition) { keys[.folder(path)] = .exclusive } }
        r.stepKeys = keys
        return await acquire(r, keys)
    }
    /// The paths a changing step's post-condition names: the files and folders it writes.
    static func writePaths(_ condition: Postcondition?) -> [String] {
        switch condition {
        case .fileExists(let p, _, _)?, .fileAbsent(let p)?, .folderContains(let p, _)?:
            [URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL.path]
        case .all(let list)?, .any(let list)?: list.flatMap { writePaths($0) }
        default: []
        }
    }
    /// Each path (overlap covers ancestors), its parent only for create/delete/rename; never `/` or `~`.
    static func pathKeys(_ urls: [URL], structural: Bool, home: String = NSHomeDirectory()) -> [String] {
        urls.flatMap { u in [u.path] + (structural && u.deletingLastPathComponent().path.count > home.count ? [u.deletingLastPathComponent().path] : []) }
            .filter { !home.hasPrefix($0) }
    }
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
        if case .app(let id) = key { return appName(id) }
        if case .site(let s) = key { return s }
        if case .folder(let p) = key { return (p as NSString).lastPathComponent }
        return key == .ax ? "the screen" : "the clipboard"
    }
    func releaseLeases(_ r: TaskRecord, keys: Set<ResourceKey>? = nil) {
        for id in locks.release(r.id, keys: keys) { parked.removeValue(forKey: id)?.resume(returning: true) }
    }
    func unpark(_ r: TaskRecord) {
        parked.removeValue(forKey: r.id)?.resume(returning: false)
        for id in locks.cancel(r.id) { parked.removeValue(forKey: id)?.resume(returning: true) }
    }
    /// Pause, a long question, Stop: the leases go back. Returns the grant count when it held any.
    @discardableResult func yieldLeases(_ r: TaskRecord) -> Int? {
        unpark(r)
        let mark = locks.held[r.id] == nil ? nil : locks.grants
        releaseLeases(r)
        return mark
    }
    /// Takes the step's leases back; true (and a re-read note) if another task took one meanwhile.
    func retakeLeases(_ r: TaskRecord, since mark: Int) async -> Bool {
        let before = locks.grantedToOthers(overlapping: r.stepKeys.keys, since: mark, except: r.id)
        guard await acquire(r, r.stepKeys), before, let convo = r.conversation else { return false }
        let note = String(format: Self.handBackNote, stepNames(r))
        r.log.write("hand_back_note")
        if convo.messages.last?["role"]?.stringValue == "user" {
            convo.messages.append(MessagesRequest.systemMessage(note))
        } else {
            convo.pendingNote = [convo.pendingNote, note].compactMap { $0 }.joined(separator: "\n")
        }
        return true
    }
    func leave(_ r: TaskRecord) {
        slotted.remove(r.id)
        r.slotSince = nil
        r.askTimer?.cancel()
        yieldLeases(r)
    }
    enum CallLease { case held(Set<ResourceKey>), halt, notRun(String) }
    func stepNames(_ r: TaskRecord) -> String { r.stepKeys.keys.sorted().map(describe).joined(separator: ", ") }
    func handBackNotRun(_ r: TaskRecord) -> String { "Not run: another task used \(stepNames(r)) in the meantime. Re-read first." }
    /// Waits for `ax`/`pasteboard` holding the step's leases; any other busy key: all goes back, call not run.
    func takeCallLeases(_ r: TaskRecord, _ ready: ReadyCall) async -> CallLease {
        guard !ready.simulate else { return .held([]) }
        var call: [ResourceKey: LeaseMode] = [:]
        if ready.tool.tier == .accessibility || ready.tool.tier == .vision { call[.ax] = .exclusive }
        if ready.call.name.contains("clipboard") { call[.pasteboard] = .exclusive }
        while !call.isEmpty, !r.stopped, case .busy(let key) = locks.tryAcquire(call, for: r.id) {
            locks.enqueue(call, for: r.id)
            if await park(r, .resourceBusy, describe(key)) { setActive(r); break }
            if await holdIfPaused(r) { return .notRun(handBackNotRun(r)) }
        }
        if r.stopped { return .halt }
        let mode: LeaseMode = ready.effect == .read ? .shared : .exclusive
        let structural = mode == .exclusive && ["move", "rename", "create", "trash", "delete", "copy"].contains(where: ready.call.name.contains)
        let paths = Self.pathKeys(inspector.paths(input: ready.input), structural: structural)
        var apps: [ResourceKey: LeaseMode] = [:]
        for key in ready.apps.map({ ResourceKey.app($0) }) + paths.map({ .folder($0) })
        where r.stepKeys[key] == nil || (mode == .exclusive && r.stepKeys[key] == .shared) {
            apps[key] = mode
        }
        let extra = Set(apps.keys).subtracting(r.stepKeys.keys)
        defer { for key in apps.keys where r.stepKeys[key] != nil { r.stepKeys[key] = .exclusive } }
        guard !apps.isEmpty, locks.tryAcquire(apps, for: r.id) != .granted else { return .held(Set(call.keys).union(extra)) }
        let names = apps.keys.sorted().map(describe).joined(separator: ", ")
        r.log.write("late_lease", ["tool": .string(ready.call.name), "busy": .string(names)])
        releaseLeases(r)
        guard await acquire(r, r.stepKeys.merging(apps) { $1 }) else { return .halt }
        releaseLeases(r, keys: extra)
        return .notRun("Not run: \(names) was in use by another task. " + String(format: Self.handBackNote, names) + " Then call again.")
    }
    public func steer(_ id: TaskID, text: String) {
        guard let r = record(id), !r.state.isFinished, !text.isEmpty else { return }
        foremost = id
        r.log.write("steer", ["text": .string(text)])
        if r.state == .awaitingStart { return revisePlan(id, instruction: r.snapshot.instruction + "\n" + text) }
        if r.state == .queued {
            r.taint.trust(text)
            r.snapshot.instruction += "\n" + text
        } else {
            r.steerText = [r.steerText, text].compactMap { $0 }.joined(separator: "\n")
        }
        publish()
    }
    /// At an action boundary: re-plans from the verified steps with the user's revision (`replan`).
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
            let ask = AutopilotPendingRequest(reason: .question, prompt: "Start this as a new task instead?", details: [text],
                                              choices: ["Start as a new task", "Discard"])
            if Self.isYes(await waitForUser(r, ask, state: .awaitingUser(.question)), yes: "Start as a new task"), !r.stopped {
                _ = submit(AutopilotSubmission(instruction: text))
            }
            return r.stopped ? .halt : nil
        }
    }
    /// One synchronous pass with no file I/O; logs and checkpoints follow in `drainStops`.
    public func stopAll() {
        let started = env.now()
        let live = records.filter { !$0.state.isFinished }
        locks.releaseAll(); suspendedForLock = false  // the user is back
        for r in live {
            r.stopped = true
            r.runner?.cancel()
            leave(r)
            stopActiveClock(r)
            r.snapshot.pending = nil
            r.snapshot.summary = "Stopped by you (Stop all)."
            r.snapshot.state = .done(.stopped)
            if let w = r.waiter { r.waiter = nil; w.resume(returning: .decline) }
            if let w = r.pauseWaiter { r.pauseWaiter = nil; w.resume() }
        }
        publish(); pump()
        let ms = env.now().timeIntervalSince(started) * 1000
        pendingStops += live.map { ($0, ms) }
        Task { @MainActor in drainStops() }
    }
    /// The deferred half of Stop all; also run first by `interruptAll`, so a quit cannot skip it.
    func drainStops() {
        let list = pendingStops
        pendingStops = []
        guard !list.isEmpty else { return }
        publishHeld = true
        for (r, ms) in list {
            finalize(r, .stopped, summary: "Stopped by you (Stop all).", pumpNext: false, flipped: true)
            r.log.write("stop_latency", ["ms": .double(ms), "all": true])
        }
        publishHeld = false
        publish()
    }
    /// Queue positions; foreground: the one asking, else the last started or steered, else the oldest.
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
