import Foundation
import QalmCore

/// The Autopilot engine (spec 10A.4, 10A.5): queue, loop and states, planner, per-step
/// verification, budgets, the policy gate, taint and injection handling, undo and audit.
///
/// Up to `autopilot.parallel.maxTasks` tasks run at once (Orchestrator/); others queue (up to 10).
/// The engine is idle-free: with no task it holds no timer, no observer and no connection (10A.7 item 2).
@MainActor public final class AutopilotEngine: AutopilotControlling {
    public static let maxQueued = 10
    public static let maxFinished = 50
    static let maxPauseTurnContinuations = 5

    let env: AutopilotEnvironment
    var records: [TaskRecord] = []
    private var observers: [UInt64: @MainActor ([AutopilotTaskSnapshot]) -> Void] = [:]
    private var nextObserverID: UInt64 = 0
    private var lifecycleInstalled = false
    let inspector: CallInspector
    /// Queued and running tasks, for housekeeping off the main actor.
    let liveTasks = LiveTaskIDs()
    /// The most recent log pruning, so a caller (or a test) can await it rather than poll.
    var lastPruning: Task<[String], Never>?
    /// The launch restore of interrupted tasks (PRD 4.9 rule 1), so a test can await it.
    public internal(set) var lastRestore: Task<[TaskID], Never>?
    /// Outward actions in the last day across tasks (PRD 8.2 rate limits).
    var rateLimiter = RateLimiter()
    // Phase 4a (AutopilotEngine+Parallel.swift): leases, tasks holding a slot, parked waits.
    var locks = ResourceLocks()
    var slotted: Set<TaskID> = []
    var parked: [TaskID: CheckedContinuation<Bool, Never>] = [:]
    var foremost: TaskID?
    var publishHeld = false
    var pendingStops: [(TaskRecord, Double)] = []
    /// Set on sleep or lock: nothing starts, plans or gets a slot until the user resumes a task or submits one.
    var suspendedForLock = false

    public init(environment: AutopilotEnvironment) {
        env = environment
        inspector = CallInspector(resolveApp: environment.resolveApp)
    }

    // MARK: - AutopilotControlling

    public func submit(instruction: String) -> TaskID { submit(instruction: instruction, originApp: nil) }

    /// Queues a task and records the app it was typed in front of; every tool call of the task
    /// gets it (`frontmost_document`).
    public func submit(instruction: String, originApp: AutopilotTaskOrigin?) -> TaskID {
        submit(AutopilotSubmission(instruction: instruction, originApp: originApp))
    }

    /// Queues a structured submission; it is kept in the task's `task.json` (PRD 4.9).
    public func submit(_ submission: AutopilotSubmission) -> TaskID {
        suspendedForLock = false
        let id = TaskID()
        let instruction = submission.instruction
        let originApp = submission.originApp
        let record = makeRecord(id: id, instruction: instruction)
        record.originApp = originApp
        record.submission = submission
        record.snapshot.entry = submission.entry
        record.snapshot.jobID = submission.jobID
        record.snapshot.autonomy = submission.autonomy ?? env.settings.get(.autopilotAutonomyLevel)
        records.append(record)
        liveTasks.insert(id)
        record.log.write("instruction", ["instruction": .string(instruction),
                                         "origin_app": originApp.map { .string($0.bundleID ?? "pid \($0.pid)") } ?? .null])
        let queued = records.filter { $0.state == .queued }.count
        if queued > Self.maxQueued {
            finalize(record, .failed, summary: "You already have \(Self.maxQueued) tasks queued. Try again when one finishes.")
        } else {
            checkpoint(record)
            publish()
            pump()
        }
        return id
    }

    public func approvePlan(_ id: TaskID) {
        guard let r = record(id), r.state == .awaitingStart else { return }
        resumeWaiter(r, with: .approve)
    }

    public func revisePlan(_ id: TaskID, instruction: String) {
        guard let r = record(id), r.state == .awaitingStart else { return }
        resumeWaiter(r, with: .text(instruction))
    }

    public func pause(_ id: TaskID) {
        guard let r = record(id), !r.state.isFinished, r.state != .queued, !r.pauseRequested else { return }
        r.pauseRequested = true
        unpark(r)
        if r.state == .running || r.state == .planning {
            stopActiveClock(r)
            setState(r, .paused)
        }
        r.log.write("paused")
    }

    public func resume(_ id: TaskID) {
        guard let r = record(id), r.pauseRequested else { return }
        r.pauseRequested = false
        suspendedForLock = false
        defer { pump() }
        r.log.write("resumed")
        if r.state == .paused {
            startActiveClock(r)
            setState(r, r.approved ? .running : .planning)
        }
        if let w = r.pauseWaiter {
            r.pauseWaiter = nil
            w.resume()
        }
    }

    /// Stop: the state is `stopped` before this returns; the model stream and the running tool
    /// are cancelled; no further tool call starts (every start checks `stopped` on the main
    /// actor first). One file operation already in progress may complete and is journaled.
    public func stop(_ id: TaskID) {
        guard let r = record(id), !r.state.isFinished else { return }
        let started = env.now()
        r.stopped = true; suspendedForLock = false  // the user is back
        r.runner?.cancel()
        finalize(r, .stopped, summary: "Stopped by you.")
        r.log.write("stop_latency", ["ms": .double(env.now().timeIntervalSince(started) * 1000)])
    }

    public func answer(_ answer: AutopilotAnswer, for id: TaskID) {
        guard let r = record(id), r.waiter != nil else { return }
        if case .awaitingStart = r.state {
            // The plan card answers through approvePlan and revisePlan; accept the equivalents.
            switch answer {
            case .approve, .rememberAndApprove, .grant: resumeWaiter(r, with: .approve)
            case .text: resumeWaiter(r, with: answer)
            case .decline: stop(id)
            case .choice: resumeWaiter(r, with: .approve)
            }
            return
        }
        resumeWaiter(r, with: answer)
    }

    public func undo(_ id: TaskID) {
        guard let r = record(id), r.state.isFinished, !r.journal.isEmpty else { return }
        let journal = r.journal
        let performer = env.undoPerformer
        journal.setScope(undoScope, trashRoot: env.trashRoot)
        Task { @MainActor [weak self] in
            let results = await journal.undoAll(using: performer)
            r.log.write("undo", ["results": .array(results.map { .string($0.text) })])
            r.snapshot.canUndo = !journal.isEmpty
            r.snapshot.canResume = false
            r.snapshot.summary = ([r.snapshot.summary ?? ""] + ["Undo:"] + results.map(\.text))
                .filter { !$0.isEmpty }.joined(separator: "\n")
            self?.checkpoint(r)
            self?.publish()
        }
    }

    public var tasks: [AutopilotTaskSnapshot] {
        let active = records.filter(\.isActive).map(\.snapshot)
        let queued = records.filter { $0.state == .queued }.prefix(Self.maxQueued).map(\.snapshot)
        let finished = records.filter { $0.state.isFinished }.suffix(Self.maxFinished).reversed().map(\.snapshot)
        return decorate(active + queued + finished)
    }

    public func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken {
        nextObserverID += 1
        let id = nextObserverID
        observers[id] = onChange
        return ObservationToken { [weak self] in
            Task { @MainActor in self?.observers[id] = nil }
        }
    }

    /// Observers attached (Diagnostics; 10A.7 item 2).
    public var observerCount: Int { observers.count }

    /// Cancels every task and marks it `interrupted` (qalm quitting or the feature switched off).
    /// A task with an approved plan and work left offers Resume at the next launch (PRD 4.9);
    /// nothing resumes by itself.
    public func interruptAll() {
        drainStops()
        for r in records where !r.state.isFinished {
            r.stopped = true
            r.runner?.cancel()
            // Approved and not finished: steps, or at least the final check, are left.
            r.snapshot.canResume = r.approved && r.plan != nil
            finalize(r, .interrupted, summary: "Interrupted: qalm quit or a background task was switched off.", pumpNext: false)
        }
        uninstallLifecycle()
    }

    /// The audit log of a task, for the panel's step log and export.
    public func auditRecords(_ id: TaskID) -> [[String: JSON]] { record(id)?.log.records() ?? [] }

    /// The typed step log (Core), built from the audit log. The file is read off the main actor;
    /// a task no longer in memory is read from its folder while the log is kept.
    public func stepLog(for id: TaskID) async -> [AutopilotStepLogEntry] {
        let log = record(id)?.log ?? env.auditStore.log(for: id)
        return await Task.detached(priority: .utility) { AuditStepLog.entries(from: log.records()) }.value
    }

    // MARK: - Records and state

    func record(_ id: TaskID) -> TaskRecord? { records.first { $0.id == id } }

    private func makeRecord(id: TaskID, instruction: String) -> TaskRecord {
        let journal = UndoJournal(fileURL: env.auditStore.journalURL(for: id), probe: env.auditStore.writeProbe)
        journal.setScope(undoScope, trashRoot: env.trashRoot)
        return TaskRecord(id: id, instruction: instruction, journal: journal,
                          log: env.auditStore.log(for: id, savesScreenshots: savesScreenshots, now: env.now),
                          maxRounds: budgetRounds,
                          maxActiveSeconds: budgetSeconds,
                          maxUSD: budgetTaskUSD)
    }

    /// What Undo and resume re-check journal paths against (L11): Settings' allowed roots now.
    var undoScope: AutopilotScope { AutopilotScope(allowedRoots: AutopilotRoots.resolved(env.settings.get(.autopilotAllowedRoots))) }
    /// Settings > Autopilot: keep screenshots as evidence (off by default, M4).
    var savesScreenshots: Bool { env.settings.get(.autopilotSaveScreenshotEvidence) }

    // The budgets from Settings, clamped to the ranges the pane offers.
    var budgetRounds: Int { env.settings.get(.autopilotToolRounds).clamped(to: AutopilotSettingRanges.toolRounds) }
    var budgetSeconds: Double { env.settings.get(.autopilotActiveSeconds).clamped(to: AutopilotSettingRanges.activeSeconds) }
    var budgetTaskUSD: Double { env.settings.get(.autopilotTaskUSD).clamped(to: AutopilotSettingRanges.taskUSD) }
    var budgetDailyUSD: Double { env.settings.get(.autopilotDailyUSD).clamped(to: AutopilotSettingRanges.dailyUSD) }

    func publish() {
        // Keep the finished list bounded.
        let finished = records.filter { $0.state.isFinished }
        if finished.count > Self.maxFinished {
            let drop = Set(finished.prefix(finished.count - Self.maxFinished).map(\.id))
            records.removeAll { drop.contains($0.id) }
        }
        guard !publishHeld else { return }
        let snapshot = tasks
        for id in observers.keys.sorted() { observers[id]?(snapshot) }
    }

    func setState(_ r: TaskRecord, _ state: AutopilotTaskState) {
        guard !r.state.isFinished else { return }
        r.snapshot.state = state
        r.snapshot.elapsed = r.elapsed(now: env.now())
        r.log.write("state", ["state": .string(Self.describe(state))])
        checkpoint(r)
        publish()
    }

    /// Running (or planning) unless a pause was asked for.
    func setActive(_ r: TaskRecord) {
        guard !r.stopped else { return }
        if r.pauseRequested {
            stopActiveClock(r)
            setState(r, .paused)
        } else {
            startActiveClock(r)
            setState(r, r.approved ? .running : .planning)
        }
    }

    func startActiveClock(_ r: TaskRecord) {
        if r.activeSince == nil { r.activeSince = env.now() }
    }

    func stopActiveClock(_ r: TaskRecord) {
        if let since = r.activeSince {
            r.activeAccumulated += env.now().timeIntervalSince(since)
            r.activeSince = nil
        }
        r.snapshot.elapsed = r.activeAccumulated
    }

    /// `flipped`: Stop all already set the state; this writes the rest.
    func finalize(_ r: TaskRecord, _ outcome: AutopilotOutcome, summary: String, links: [String] = [], pumpNext: Bool = true,
                  flipped: Bool = false) {
        guard flipped || !r.state.isFinished else { return }
        stopActiveClock(r)
        r.snapshot.pending = nil
        r.snapshot.summary = summary
        r.snapshot.resultLinks = Array(NSOrderedSet(array: r.snapshot.resultLinks + links)) as? [String] ?? r.snapshot.resultLinks
        r.snapshot.canUndo = !r.journal.isEmpty
        r.snapshot.currentActivity = nil
        if let overlay = r.overlay {
            // PRD 8.10: the report of a dry run, in the summary and the log.
            let report = overlay.report(costUSD: r.snapshot.costUSD)
            r.snapshot.summary = "Preview only, nothing was changed. " + summary
            r.log.write("dry_run_report", ["lines": .array(report.map { .string($0) }),
                                           "effects": .array(overlay.effects.map { .string($0.text) }),
                                           "cost_usd": .double(r.snapshot.costUSD)])
        } else {
            r.log.write("effect_report", ["effects": .array(r.effects.map { .string($0.text) })])
        }
        r.snapshot.state = .done(outcome)
        r.snapshot.receipt = makeReceipt(r, outcome: outcome)
        if outcome != .interrupted { r.snapshot.canResume = false }
        liveTasks.remove(r.id)
        leave(r)
        r.log.write("finished", ["outcome": .string(outcome.rawValue), "summary": .string(summary),
                                 "cost_usd": .double(r.snapshot.costUSD), "rounds": .int(Int64(r.snapshot.toolRounds)),
                                 "elapsed_s": .double(r.snapshot.elapsed)])
        if let w = r.waiter { r.waiter = nil; w.resume(returning: .decline) }
        if let w = r.pauseWaiter { r.pauseWaiter = nil; w.resume() }
        checkpoint(r)
        publish()
        if pumpNext {
            pump()
            pruneLogs()
        }
    }

    /// The lifecycle observer and the governor, only while a task is queued or running.
    func installLifecycle() {
        guard !lifecycleInstalled else { return }
        lifecycleInstalled = true
        env.governor?.start { [weak self] in self?.pump() }
        env.lifecycle?.start { [weak self] in
            guard let self else { return }
            self.suspendedForLock = true
            for r in self.records where r.isActive { self.pause(r.id) }
        }
    }

    func uninstallLifecycle() {
        guard lifecycleInstalled else { return }
        lifecycleInstalled = false
        env.lifecycle?.stop()
        env.governor?.stop()
    }

    func resumeWaiter(_ r: TaskRecord, with answer: AutopilotAnswer) {
        guard let w = r.waiter else { return }
        r.waiter = nil
        w.resume(returning: answer)
    }

    /// Shows `request` and waits for the user's answer. Waiting time does not count as active.
    func waitForUser(_ r: TaskRecord, _ request: AutopilotPendingRequest?, state: AutopilotTaskState) async -> AutopilotAnswer {
        guard !r.stopped else { return .decline }
        stopActiveClock(r)
        r.snapshot.pending = request
        if let request {
            r.log.write("ask", ["reason": .string(request.reason.rawValue), "prompt": .string(request.prompt),
                                "details": .array(request.details.map { .string($0) }),
                                "choices": .array(request.choices.map { .string($0) }), "tainted": .bool(request.tainted),
                                "flagged": .array(request.flaggedProvenance.map { .string($0) })])
        }
        setState(r, state)
        armLeaseYield(r)
        let answer = await withCheckedContinuation { (c: CheckedContinuation<AutopilotAnswer, Never>) in
            if r.stopped { c.resume(returning: .decline) } else { r.waiter = c }
        }
        r.askTimer?.cancel()
        if let mark = r.yieldMark { r.yieldMark = nil; r.handedBack = await retakeLeases(r, since: mark) || r.handedBack }
        r.snapshot.pending = nil
        r.log.write("answer", ["answer": .string(Self.describe(answer)), "stopped": .bool(r.stopped)])
        if !r.stopped { setActive(r) }
        return answer
    }

    /// A question open 120 s gives the step's leases back (Phase 4a); the answer takes them again.
    func armLeaseYield(_ r: TaskRecord) {
        guard locks.held[r.id] != nil else { return }
        let timer = env.timer
        r.askTimer = Task { @MainActor [weak self] in
            guard (try? await timer(.seconds(120))) != nil, let self, r.waiter != nil else { return }
            r.yieldMark = self.yieldLeases(r)
        }
    }

    /// Holds while paused, without leases or slot (Phase 4a); true if another task used them meanwhile.
    @discardableResult func holdIfPaused(_ r: TaskRecord) async -> Bool {
        guard r.pauseRequested && !r.stopped else { return false }
        let mark = yieldLeases(r)
        let hadSlot = slotted.remove(r.id) != nil
        if hadSlot { pump() }
        while r.pauseRequested && !r.stopped {
            stopActiveClock(r)
            if r.state != .paused { setState(r, .paused) }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if !r.pauseRequested || r.stopped { c.resume() } else { r.pauseWaiter = c }
            }
        }
        if hadSlot, !(await takeSlot(r)) { return false }
        guard let mark else { return false }
        return await retakeLeases(r, since: mark)
    }

    // MARK: - Running a task

    func start(_ r: TaskRecord) {
        foremost = r.id
        r.userApp = env.frontmostApp()
        let roots = AutopilotRoots.resolved(env.settings.get(.autopilotAllowedRoots))
        r.actSystem = Prompts.actSystem(roots: roots)
        r.engineToolList = engineTools().filter { $0.tier != .vision || visionAvailable }
        r.engineTools = Dictionary(r.engineToolList.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        if r.snapshot.startedAt == nil { r.snapshot.startedAt = env.now() }
        startActiveClock(r)
        setState(r, .planning)
        r.runner = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runTask(r)
        }
    }

    var visionAvailable: Bool {
        env.screenRecordingGranted() && !env.settings.get(.autopilotNeverSendScreenshots)
    }

    private func engineTools() -> [any EngineTool] {
        let resolve = env.resolveApp
        let capture: (any WindowCapturing)? = visionAvailable ? env.capture : nil
        return [
            AXSnapshotTool(ax: env.ax, resolveApp: resolve),
            AXPressTool(ax: env.ax, capture: capture, resolveApp: resolve),
            AXSetValueTool(ax: env.ax, capture: capture, resolveApp: resolve),
            AXMenuTool(ax: env.ax, capture: capture, resolveApp: resolve),
            WindowScreenshotTool(capture: env.capture, resolveApp: resolve),
            AXPressAtTool(ax: env.ax, capture: capture, resolveApp: resolve),
        ]
    }

    /// Plan, then each step in its own conversation, then the goal check (PRD 4.3).
    private func runTask(_ r: TaskRecord) async {
        do {
            if r.approved {
                // A resumed task: the plan the user approved stands (PRD 4.9 rule 2).
                setActive(r)
            } else {
                guard try await planPhase(r) else { return }
            }
            guard await takeSlot(r) else { return }
            var index = 0
            while index < r.planned.count {
                if r.stopped || r.state.isFinished { return }
                let status = r.planned[index].step.status
                if status == .verified || status == .skipped {
                    index += 1
                    continue
                }
                guard await enterStep(r, index) else { return }
                let end: StepConversation.End
                defer { releaseLeases(r) }
                if let point = r.resume, point.index == index {
                    r.resume = nil
                    end = try await resumeStep(r, index, point)
                } else {
                    end = try await runStep(r, index)
                }
                switch end {
                case .halt:
                    return
                case .verified(let summary):
                    r.stepSummaries[r.planned[index].step.id] = summary
                    setStepStatus(r, index, .verified)
                    index += 1
                case .skipped:
                    r.userSkipped = true
                    setStepStatus(r, index, .skipped)
                    index += 1
                case .replanned:
                    index = 0
                case .finished(let outcome, let summary, let links):
                    if outcome != .succeeded {
                        finalize(r, outcome, summary: summary, links: links)
                        return
                    }
                    r.stepSummaries[r.planned[index].step.id] = summary
                    setStepStatus(r, index, .verified)
                    for later in r.planned.indices.dropFirst(index + 1) where r.planned[later].step.status == .pending {
                        setStepStatus(r, later, .skipped)
                    }
                    await goalCheck(r, summary: summary, links: links)
                    return
                }
            }
            if r.stopped || r.state.isFinished { return }
            let last = r.planned.last.flatMap { r.stepSummaries[$0.step.id] }
            await goalCheck(r, summary: last ?? "Done.", links: [])
        } catch is CancellationError {
            return
        } catch AutopilotModelError.api(let error) {
            guard !r.stopped else { return }
            r.log.write("error", ["message": .string(error.userMessage)])
            finalize(r, r.snapshot.toolRounds > 0 ? .partial : .failed, summary: error.userMessage)
        } catch {
            guard !r.stopped else { return }
            r.log.write("error", ["message": .string(String(describing: error))])
            finalize(r, .failed, summary: "A background task stopped on an unexpected error.")
        }
    }

    func setStepStatus(_ r: TaskRecord, _ index: Int, _ status: StepStatus) {
        guard r.planned.indices.contains(index) else { return }
        r.planned[index].step.status = status
        if var plan = r.plan, plan.steps.indices.contains(index) {
            plan.steps[index].status = status
            r.plan = plan
            r.snapshot.plan = plan
        }
        r.log.write("step_status", ["step": .int(Int64(r.planned[index].step.id)), "status": .string(status.rawValue)])
        if status == .verified || status == .skipped { saveBlackboard(r) }
        checkpoint(r)
        publish()
    }

    static func resultBlock(_ id: String, _ text: String, isError: Bool, image: Data?) -> JSON {
        var block: [String: JSON] = ["type": "tool_result", "tool_use_id": .string(id)]
        if let image {
            block["content"] = .array([
                ["type": "text", "text": .string(text)],
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                             "data": .string(image.base64EncodedString())]],
            ])
        } else {
            block["content"] = .string(text)
        }
        if isError { block["is_error"] = true }
        return .object(block)
    }

    // MARK: - Model calls and cost

    /// One model call. API failures worth retrying (5xx, a dropped connection) are retried with
    /// backoff (PRD 6.3 "Transient": 0.5 s, 2 s, 6 s); 429 and 529 are retried by the client.
    func modelTurn(_ r: TaskRecord, _ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        var attempt = 0
        while true {
            do {
                let turn = try await env.model.turn(request)
                if r.stopped { throw CancellationError() }
                return turn
            } catch AutopilotModelError.api(let error) where FailureClassifier.isTransient(error) && attempt < FailureClassifier.backoff.count {
                if r.stopped { throw CancellationError() }
                r.log.write("retry", ["class": .string(FailureClass.transient.rawValue), "purpose": .string(request.purpose.rawValue),
                                      "error": .string(error.userMessage), "attempt": .int(Int64(attempt + 1))])
                try await env.sleep(FailureClassifier.backoff[attempt])
                attempt += 1
            }
        }
    }

    /// One helper turn (verify, classify): accounted and logged, errors thrown to the caller.
    func helperTurn(_ r: TaskRecord, _ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        do {
            let turn = try await env.model.turn(request)
            account(r, usage: turn.usage, purpose: request.purpose, escalated: request.escalated)
            r.log.write(request.purpose.rawValue, ["reply": .string(AuditLog.truncated(turn.text)), "stop_reason": .string(turn.stopReason),
                                                   "escalated": .bool(request.escalated), "usage": Self.usageJSON(turn.usage)])
            return turn
        } catch {
            r.log.write(request.purpose.rawValue, ["error": .string(String(describing: error)), "escalated": .bool(request.escalated)])
            throw error
        }
    }

    /// A `classify` turn with structured output (r3). Nil when it failed in any way: an error, a
    /// refusal, or a reply that is not a JSON object with exactly the schema's keys. Callers
    /// treat nil as the more cautious answer (fail closed).
    func askStructured(_ r: TaskRecord, purpose: AutopilotModelRequest.Purpose, system: String, text: String,
                       schema: JSON) async -> [String: JSON]? {
        let request = AutopilotModelRequest(purpose: purpose, system: system,
                                            messages: [["role": "user", "content": .string(text)]], outputSchema: schema)
        guard let turn = try? await helperTurn(r, request), turn.stopReason != "refusal" else { return nil }
        return StructuredReply.object(from: turn.text, schema: schema)
    }

    func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool = false) -> String {
        if let identifying = env.model as? any ModelIdentifying { return identifying.modelID(for: purpose, escalated: escalated) }
        return LiveAutopilotModel.defaultModel(for: purpose, escalated: escalated).rawValue
    }

    func account(_ r: TaskRecord, usage: Usage, purpose: AutopilotModelRequest.Purpose, escalated: Bool = false) {
        let cost = env.settings.get(.autopilotPriceTable).cost(of: usage, model: modelID(for: purpose, escalated: escalated))
        r.snapshot.usage = r.snapshot.usage + usage
        r.snapshot.costUSD += cost
        r.snapshot.elapsed = r.elapsed(now: env.now())
        let today = DailySpend.dayKey(for: env.now())
        var daily = env.settings.get(AutopilotSettings.dailySpend)
        if daily.day != today { daily = DailySpend(day: today, usd: 0) }
        daily.usd += cost
        env.settings.set(AutopilotSettings.dailySpend, daily)
        publish()
    }

    static func usageJSON(_ u: Usage) -> JSON {
        ["input_tokens": .int(Int64(u.inputTokens)), "output_tokens": .int(Int64(u.outputTokens)),
         "cache_read_input_tokens": .int(Int64(u.cacheReadInputTokens)),
         "cache_creation_input_tokens": .int(Int64(u.cacheCreationInputTokens))]
    }

    // MARK: - Budgets

    /// Pauses and asks when a budget is reached (10A.4). False when the task ended.
    func checkBudgets(_ r: TaskRecord) async -> Bool {
        while let reason = budgetReason(r) {
            r.log.write("budget", ["reason": .string(reason)])
            let request = AutopilotPendingRequest(reason: .budget, prompt: "Continue for \(AutopilotSettings.extraRounds) more steps?",
                                                  details: [reason], choices: ["Continue", "Stop"])
            let answer = await waitForUser(r, request, state: .awaitingUser(.budget))
            if r.stopped { return false }
            guard Self.isYes(answer, yes: "Continue") else {
                finalize(r, .partial, summary: "Paused at its budget (\(reason)) and stopped by you.")
                return false
            }
            extendBudgets(r)
        }
        return true
    }

    func budgetReason(_ r: TaskRecord) -> String? {
        if r.snapshot.toolRounds >= r.maxRounds {
            return "It has used \(r.snapshot.toolRounds) tool rounds."
        }
        let elapsed = r.elapsed(now: env.now())
        if elapsed >= r.maxActiveSeconds {
            return "It has been working for \(Int(elapsed / 60)) min \(Int(elapsed) % 60) s."
        }
        if r.snapshot.costUSD >= r.maxUSD {
            return String(format: "It has cost $%.2f of its $%.2f budget.", r.snapshot.costUSD, r.maxUSD)
        }
        let daily = env.settings.get(AutopilotSettings.dailySpend)
        let cap = budgetDailyUSD + r.dailyExtraUSD
        if daily.day == DailySpend.dayKey(for: env.now()), daily.usd >= cap {
            return String(format: "A background task has spent $%.2f today (limit $%.2f).", daily.usd, cap)
        }
        return nil
    }

    private func extendBudgets(_ r: TaskRecord) {
        let fraction = Double(AutopilotSettings.extraRounds) / Double(budgetRounds)
        r.maxRounds = max(r.maxRounds, r.snapshot.toolRounds) + AutopilotSettings.extraRounds
        r.maxActiveSeconds = max(r.maxActiveSeconds, r.elapsed(now: env.now())) + fraction * budgetSeconds
        r.maxUSD = max(r.maxUSD, r.snapshot.costUSD) + fraction * budgetTaskUSD
        let daily = env.settings.get(AutopilotSettings.dailySpend).usd
        let cap = budgetDailyUSD
        r.dailyExtraUSD = max(r.dailyExtraUSD, daily - cap) + fraction * cap
        r.log.write("budget_extended", ["rounds": .int(Int64(r.maxRounds)), "seconds": .double(r.maxActiveSeconds),
                                        "usd": .double(r.maxUSD)])
    }

    // MARK: - Helpers

    static func isYes(_ answer: AutopilotAnswer, yes: String) -> Bool {
        switch answer {
        case .approve, .rememberAndApprove, .grant: true
        case .choice(let c): c == yes
        case .decline, .text: false
        }
    }

    static func describe(_ state: AutopilotTaskState) -> String {
        switch state {
        case .queued: "queued"
        case .planning: "planning"
        case .awaitingStart: "awaitingStart"
        case .running: "running"
        case .paused: "paused"
        case .awaitingUser(let why): "awaitingUser(\(why.rawValue))"
        case .waiting(let hold): "waiting(\(hold.rawValue))"
        case .done(let outcome): "done(\(outcome.rawValue))"
        }
    }

    static func describe(_ answer: AutopilotAnswer) -> String {
        switch answer {
        case .approve: "approve"
        case .decline: "decline"
        case .choice(let c): "choice: \(c)"
        case .text(let t): "text: \(t)"
        case .rememberAndApprove: "rememberAndApprove"
        case .grant(let g): "grant: \(g.actionClass.rawValue)"
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
