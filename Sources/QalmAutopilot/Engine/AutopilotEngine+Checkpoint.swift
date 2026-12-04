import Foundation
import QalmCore

/// Where a resumed task picks up (PRD 4.9 rules 2 and 3): the first step that is not verified,
/// the call that was in flight, and what the step had done before qalm quit.
struct ResumePoint {
    var index: Int
    var intent: IntentFile?
    /// Lines for the fresh conversation's brief (rule 4).
    var progress: [String]
}

/// What a resumed step's fresh conversation starts with.
struct ResumeBrief {
    var lines: [String]
    /// An idempotent call to run again, or a non-idempotent one the user chose to send again.
    var rerun: AutopilotToolCall?
}

/// Persistence, checkpoints and resume (PRD 4.9, Appendix A): `task.json` after every state
/// change, `blackboard.json` after every step, each step conversation appended per turn, the
/// write-ahead `intent.json` around every changing call, and Resume for tasks a quit or a crash
/// cut off. Conversations are never replayed: a resumed step gets a fresh one.
extension AutopilotEngine {
    // MARK: - Writing

    /// Writes `task.json` (atomically: temp, fsync, rename).
    func checkpoint(_ r: TaskRecord) {
        env.auditStore.saveTask(taskFile(r))
    }

    func taskFile(_ r: TaskRecord) -> TaskFile {
        let (state, detail) = Self.fileState(r.snapshot.state)
        let keyed: ([Int: String]) -> [String: String] = { Dictionary(uniqueKeysWithValues: $0.map { (String($0.key), $0.value) }) }
        return TaskFile(
            id: r.id.rawValue, submission: r.submission, instruction: r.snapshot.instruction, state: state, detail: detail,
            interactive: r.submission.entry != .job, resumable: state == .interrupted && r.snapshot.canResume,
            resumeNotified: r.resumeNotified, approved: r.approved,
            plan: r.plan.map { TaskFile.Plan($0, r.planned) }, currentStep: r.conversation?.index,
            stepSummaries: keyed(r.stepSummaries),
            heldConditions: Dictionary(uniqueKeysWithValues: r.heldConditions.map { (String($0.key), $0.value) }),
            journalStart: Dictionary(uniqueKeysWithValues: r.journalStart.map { (String($0.key), $0.value) }),
            conversations: Dictionary(uniqueKeysWithValues: r.conversationCount.map { (String($0.key), $0.value) }),
            commitments: r.plan?.commitments ?? r.plan?.scope.commitments, grantsUsed: r.grantsUsed,
            budgets: TaskFile.Budgets(costUSD: r.snapshot.costUSD, toolRounds: r.snapshot.toolRounds,
                                      activeSeconds: r.elapsed(now: env.now()), inputTokens: r.snapshot.usage.inputTokens,
                                      outputTokens: r.snapshot.usage.outputTokens,
                                      cacheReadInputTokens: r.snapshot.usage.cacheReadInputTokens,
                                      cacheCreationInputTokens: r.snapshot.usage.cacheCreationInputTokens,
                                      maxRounds: r.maxRounds, maxActiveSeconds: r.maxActiveSeconds, maxUSD: r.maxUSD,
                                      dailyExtraUSD: r.dailyExtraUSD),
            clarifications: r.clarifications, replans: r.replans, userSkipped: r.userSkipped, taintSources: r.taint.sources,
            taint: r.taint.saved,
            injectionConfirmed: r.injectionConfirmed, outwardCount: r.outwardCount, fileOps: r.fileOps,
            fileOpsApproved: r.fileOpsApproved, grantItems: r.grantItems, receiptOutward: r.receiptOutward,
            summary: r.snapshot.summary, resultLinks: r.snapshot.resultLinks, startedAt: r.snapshot.startedAt, updatedAt: env.now())
    }

    static func fileState(_ state: AutopilotTaskState) -> (TaskFile.State, String?) {
        switch state {
        case .queued: (.queued, nil)
        case .planning: (.planning, nil)
        case .awaitingStart: (.awaitingStart, nil)
        case .running: (.running, nil)
        case .paused: (.paused, nil)
        case .awaitingUser(let why): (.awaitingUser, why.rawValue)
        case .waiting(let hold): (.waiting, hold.rawValue)
        case .done(.interrupted): (.interrupted, nil)
        case .done(let outcome): (.done, outcome.rawValue)
        }
    }

    /// Writes `blackboard.json` (after every step).
    func saveBlackboard(_ r: TaskRecord) {
        env.auditStore.saveBlackboard(r.blackboard, for: r.id)
    }

    /// Appends the conversation's turns not yet on disk to `steps/<n>/conversation.jsonl`,
    /// redacted, with images left out. The first line of each conversation says which it is.
    func persistConversation(_ r: TaskRecord, _ convo: StepConversation) {
        guard convo.persisted < convo.messages.count else { return }
        var lines: [JSON] = []
        let stamp = ISO8601DateFormatter.string(from: env.now(), timeZone: .current,
                                                formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        if convo.persisted == 0 {
            lines.append(["type": "start", "attempt": .int(Int64(convo.attempt)), "resumed": .bool(convo.resumed),
                          "toolset": .string(convo.toolset), "t": .string(stamp)])
        }
        for message in convo.messages[convo.persisted...] {
            lines.append(["type": "turn", "attempt": .int(Int64(convo.attempt)), "turn": .int(Int64(convo.turns)),
                          "role": message["role"] ?? .null, "content": Self.withoutImages(message["content"] ?? .null),
                          "t": .string(stamp)])
        }
        convo.persisted = convo.messages.count
        env.auditStore.appendConversation(lines, for: r.id, step: convo.stepID)
    }

    static func withoutImages(_ value: JSON) -> JSON {
        switch value {
        case .array(let items): return .array(items.map(withoutImages))
        case .object(let o):
            if o["type"]?.stringValue == "image" { return ["type": "image", "omitted": true] }
            return .object(o.mapValues(withoutImages))
        default: return value
        }
    }

    /// The write-ahead record of a changing call, before it runs.
    func writeIntent(_ r: TaskRecord, _ convo: StepConversation, _ ready: ReadyCall) {
        r.intentSeq += 1
        let intent = IntentFile(state: .inFlight, step: convo.stepID, stepIndex: convo.index, tool: ready.call.name,
                                inputHash: IntentFile.hash(ready.input),
                                idempotencyKey: "\(r.id.rawValue)/\(convo.stepID)/\(r.intentSeq)",
                                idempotency: ready.tool.idempotency, effect: ready.effect.rawValue,
                                input: AuditLog.redacted(ready.input), describe: ready.describe, startedAt: env.now())
        env.auditStore.writeIntent(intent, for: r.id)
    }

    /// Cleared once the call's post-condition was checked.
    func clearIntent(_ r: TaskRecord) {
        env.auditStore.writeIntent(.cleared, for: r.id)
    }

    // MARK: - Launch (rule 1)

    /// At launch: every v3 task found `running`, `paused`, `awaitingUser` or `waiting` (or
    /// interrupted by the last quit) becomes `interrupted`; one with an approved plan and work
    /// left offers Resume in the panel, with one notification for all of them. Nothing resumes by
    /// itself. v2 folders (no `task.json`) stay history. Reads off the main actor.
    @discardableResult
    public func restoreInterrupted() async -> [TaskID] {
        let store = env.auditStore
        let live = liveTasks
        let known = Set(records.map(\.id.rawValue))
        let now = env.now()
        let found: [TaskFile] = await Task.detached(priority: .utility) {
            var out: [TaskFile] = []
            for dir in store.taskDirectories() where !live.contains(dir.lastPathComponent) && !known.contains(dir.lastPathComponent) {
                let id = TaskID(rawValue: dir.lastPathComponent)
                guard var file = store.loadTask(id) else { continue }
                let cutOff = file.state.wasLive || [.queued, .planning, .awaitingStart].contains(file.state)
                if cutOff {
                    // Approved and not finished: steps or at least the final check are left.
                    file.resumable = file.approved && file.plan != nil
                    file.state = file.resumable ? .interrupted : .done
                    file.detail = file.resumable ? nil : AutopilotOutcome.interrupted.rawValue
                    file.resumeNotified = false
                    file.updatedAt = now
                    store.saveTask(file)
                    let log = store.log(for: id, now: { now })
                    if file.resumable {
                        log.write("interrupted", ["reason": "qalm quit during the task", "resumable": true])
                    } else {
                        log.write("finished", ["outcome": "interrupted", "reason": "qalm quit during the task"])
                    }
                }
                if file.state == .interrupted, file.resumable { out.append(file) }
            }
            return out.sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        }.value

        var restored: [TaskID] = []
        var toNotify: [TaskRecord] = []
        for file in found where record(TaskID(rawValue: file.id)) == nil {
            guard let r = rebuild(file) else { continue }
            r.snapshot.state = .done(.interrupted)
            r.snapshot.canResume = true
            r.snapshot.canUndo = !r.journal.isEmpty
            let next = r.planned.firstIndex { $0.step.status != .verified && $0.step.status != .skipped }
            r.snapshot.summary = "qalm quit during this task." + (next.map { " Resume continues from step \(r.planned[$0].step.id)." }
                ?? " Every step was done; Resume runs the final check.")
            records.append(r)
            restored.append(r.id)
            if !file.resumeNotified { toNotify.append(r) }
        }
        if !toNotify.isEmpty {
            let message = toNotify.count == 1
                ? "\u{201C}\(AuditLog.truncated(toNotify[0].snapshot.instruction, limit: 80))\u{201D} was cut off when qalm quit. Resume it from the task panel."
                : "\(toNotify.count) tasks were cut off when qalm quit. Resume them from the task panel."
            env.notices.show(Notice(id: "autopilot.interrupted", title: toNotify.count == 1 ? "Background task interrupted" : "Background tasks interrupted",
                                    message: message, symbol: "exclamationmark.triangle"))
            for r in toNotify {
                r.resumeNotified = true
                checkpoint(r)
            }
        }
        if !restored.isEmpty { publish() }
        return restored
    }

    /// A task record from its `task.json`, `blackboard.json` and journal. Nil when the plan no
    /// longer parses.
    func rebuild(_ file: TaskFile) -> TaskRecord? {
        guard let (plan, plannedSteps) = file.plan?.restored() else { return nil }
        let id = TaskID(rawValue: file.id)
        let store = env.auditStore
        let journal = UndoJournal(fileURL: store.journalURL(for: id), probe: store.writeProbe)
        journal.setScope(undoScope, trashRoot: env.trashRoot)
        let r = TaskRecord(id: id, instruction: file.instruction, journal: journal,
                           log: store.log(for: id, savesScreenshots: savesScreenshots, now: env.now),
                           maxRounds: file.budgets.maxRounds, maxActiveSeconds: file.budgets.maxActiveSeconds, maxUSD: file.budgets.maxUSD)
        r.submission = file.submission
        r.originApp = file.submission.originApp
        r.snapshot.entry = file.submission.entry
        r.snapshot.autonomy = file.submission.autonomy ?? env.settings.get(.autopilotAutonomyLevel)
        r.snapshot.jobID = file.submission.jobID
        r.dailyExtraUSD = file.budgets.dailyExtraUSD
        // A step that was running (or failed) when qalm quit is not verified: it runs again.
        var planned = plannedSteps
        var restoredPlan = plan
        for i in planned.indices where planned[i].step.status == .running || planned[i].step.status == .failed {
            planned[i].step.status = .pending
            restoredPlan.steps[i].status = .pending
        }
        r.plan = restoredPlan
        r.planned = planned
        r.snapshot.plan = restoredPlan
        r.approved = file.approved
        let ints: ([String: String]) -> [Int: String] = { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in Int(k).map { ($0, v) } }) }
        r.stepSummaries = ints(file.stepSummaries)
        r.heldConditions = Dictionary(uniqueKeysWithValues: file.heldConditions.compactMap { k, v in Int(k).map { ($0, v) } })
        r.journalStart = Dictionary(uniqueKeysWithValues: file.journalStart.compactMap { k, v in Int(k).map { ($0, v) } })
        r.conversationCount = Dictionary(uniqueKeysWithValues: file.conversations.compactMap { k, v in Int(k).map { ($0, v) } })
        r.clarifications = file.clarifications
        r.replans = file.replans
        r.userSkipped = file.userSkipped
        r.grantsUsed = file.grantsUsed
        r.injectionConfirmed = file.injectionConfirmed ?? false
        r.outwardCount = file.outwardCount ?? 0
        r.fileOps = file.fileOps ?? 0
        r.fileOpsApproved = file.fileOpsApproved ?? 0
        r.grantItems = file.grantItems ?? [:]
        r.receiptOutward = file.receiptOutward ?? []
        // Per-value taint survives: confirmations flag the same untrusted values (PRD 8.5).
        if let saved = file.taint {
            r.taint = TaintTracker(saved: saved)
        } else {
            for c in file.clarifications { r.taint.trust(c) }
            for source in file.taintSources { r.taint.recordUntrusted("", source: source) }
        }
        r.blackboard = store.loadBlackboard(id) ?? Blackboard()
        r.resumeNotified = file.resumeNotified
        let b = file.budgets
        r.snapshot.costUSD = b.costUSD
        r.snapshot.toolRounds = b.toolRounds
        r.snapshot.usage = Usage(inputTokens: b.inputTokens, outputTokens: b.outputTokens, cacheReadInputTokens: b.cacheReadInputTokens,
                                 cacheCreationInputTokens: b.cacheCreationInputTokens)
        r.activeAccumulated = b.activeSeconds
        r.snapshot.elapsed = b.activeSeconds
        r.snapshot.summary = file.summary
        r.snapshot.resultLinks = file.resultLinks
        r.snapshot.startedAt = file.startedAt
        return r
    }

    // MARK: - Resume (rules 2 to 5)

    /// Resumes an interrupted task from its first unverified step. Verified steps are not re-run;
    /// their blackboard values are reused. Pending journal entries are settled against the disk
    /// first. The task queues like a new one.
    public func resumeInterrupted(_ id: TaskID) {
        guard let old = record(id), old.snapshot.canResume, old.state == .done(.interrupted) else { return }
        guard let file = env.auditStore.loadTask(id), file.resumable || file.state == .interrupted,
              let r = rebuild(file), r.approved else {
            old.snapshot.canResume = false
            old.snapshot.summary = (old.snapshot.summary ?? "") + "\nThis task can no longer be resumed."
            checkpoint(old)
            publish()
            return
        }
        // L11: the journal on disk is not trusted; entries outside the scope are refused (Undo
        // re-checks them too and never performs them).
        let refused = r.journal.refusals()
        if !refused.isEmpty { r.log.write("journal_refused", ["entries": .array(refused.map { .string($0) })]) }
        let settled = r.journal.reconcile()
        let index = r.planned.firstIndex { $0.step.status != .verified && $0.step.status != .skipped }
        let intent = env.auditStore.loadIntent(id)
        var progress: [String] = []
        if let index {
            let step = r.planned[index].step
            let start = r.journalStart[step.id] ?? r.journal.entries.count
            let landed = Array(r.journal.entries.dropFirst(start))
            if !landed.isEmpty {
                progress.append("\(landed.count) change\(landed.count == 1 ? "" : "s") in this step landed before qalm quit:")
                progress += landed.prefix(40).map { "- " + Self.describe($0) }
                if landed.count > 40 { progress.append("- … and \(landed.count - 40) more") }
            } else {
                progress.append("No change in this step had landed before qalm quit.")
            }
            if let intent, intent.step == step.id {
                progress.append("In flight when qalm quit: \(intent.describe ?? intent.tool ?? "a call").")
                let remaining = Self.remainingSources(intent.input)
                if !remaining.isEmpty {
                    progress.append("Of that call, these \(remaining.count) item\(remaining.count == 1 ? " is" : "s are") still where they were:")
                    progress += remaining.prefix(40).map { "- \($0)" }
                }
            }
        }
        r.resume = index.map { ResumePoint(index: $0, intent: intent?.step == r.planned[$0].step.id ? intent : nil, progress: progress) }
        r.snapshot.summary = nil
        r.snapshot.canUndo = !r.journal.isEmpty
        r.log.write("resume", ["from_step": index.map { .int(Int64(r.planned[$0].step.id)) } ?? .null,
                               "intent": intent.flatMap { $0.tool.map { .string($0) } } ?? .null,
                               "journal_settled": .int(Int64(settled))])
        if let i = records.firstIndex(where: { $0.id == id }) { records[i] = r } else { records.append(r) }
        liveTasks.insert(id)
        publish()
        checkpoint(r)
        pump()
    }

    /// Rule 3, the call in flight, then rule 4, a fresh conversation for the rest of the step.
    func resumeStep(_ r: TaskRecord, _ index: Int, _ point: ResumePoint) async throws -> StepConversation.End {
        let step = r.planned[index].step
        var rerun: AutopilotToolCall?
        if let intent = point.intent {
            let check = await readStepCondition(r, step)
            if r.stopped { return .halt }
            let found: String = switch check { case .holds?: "holds"; case .fails?: "fails"; case .unknown?: "unknown"; case nil: "none" }
            r.log.write("resume_intent", ["step": .int(Int64(step.id)), "tool": .string(intent.tool ?? ""),
                                          "idempotency": .string(intent.idempotency?.rawValue ?? ""), "postcondition": .string(found),
                                          "key": .string(intent.idempotencyKey ?? "")])
            if case .holds(let why)? = check {
                // The effect landed: the step is verified and the task moves on.
                clearIntent(r)
                r.log.write("step_verified", ["step": .int(Int64(step.id)), "evidence": .string("after resume: \(why)")])
                return .verified(r.stepSummaries[step.id] ?? step.title)
            }
            let tool = r.engineTools[intent.tool ?? ""] ?? env.tools.tool(named: intent.tool ?? "")
            let idempotency = intent.idempotency ?? tool?.idempotency ?? .nonIdempotent
            let readable: Bool = if case .fails? = check { true } else { false }
            let call = intent.input.flatMap { input in
                intent.tool.map { AutopilotToolCall(id: "toolu_resume_\(r.intentSeq)", name: $0, inputJSON: input.encoded()) }
            }
            if idempotency == .idempotent {
                rerun = call
            } else if idempotency == .nonIdempotent && !readable {
                // Never retried blind (R3 §3): the user checks and says.
                let words = Self.inFlightWords(tool: intent.tool ?? "", actionClass: tool.flatMap { t in intent.input.flatMap { t.actionClass(for: $0) } })
                let request = AutopilotPendingRequest(reason: .question,
                                                      prompt: "I may have \(words.past) this before qalm quit. Check \(words.place), then choose.",
                                                      details: [intent.describe ?? intent.tool ?? ""],
                                                      choices: ["It was \(words.past)", "\(words.verb) it now"], tainted: r.taint.isTainted,
                                                      requestKind: .unverified)
                let answer = await waitForUser(r, request, state: .awaitingUser(.question))
                if r.stopped { return .halt }
                switch answer {
                case .choice("It was \(words.past)"):
                    clearIntent(r)
                    r.log.write("verify", ["mode": "user", "result": "verified", "ok": true, "step": .int(Int64(step.id)),
                                           "evidence": "the user checked it landed before qalm quit"])
                    return .verified(r.stepSummaries[step.id] ?? step.title)
                case .choice("\(words.verb) it now"):
                    rerun = call
                default:
                    stop(r.id)
                    return .halt
                }
            }
            clearIntent(r)
        }
        var lines = point.progress
        if step.surface == .web {
            lines.append("Web pages were not restored: start again from the step's start page. Anything that was submitted is covered above.")
        }
        return try await runStep(r, index, resume: ResumeBrief(lines: lines, rerun: rerun))
    }

    /// The step's planned post-condition, read by code. Nil when it has none or only a judged one,
    /// or a value it refers to is missing: the state cannot be read.
    private func readStepCondition(_ r: TaskRecord, _ step: AutopilotPlanStep) async -> PostconditionResult? {
        guard let condition = step.postcondition, condition.isDeterministic,
              let resolved = PostconditionJSON.resolve(condition, blackboard: r.blackboard.plain) else { return nil }
        let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax, blackboard: r.blackboard.plain)
        return await checker.evaluate(resolved)
    }

    /// Wording for the in-flight question (PRD 4.9 rule 3): "I may have sent this before qalm
    /// quit. Check Sent, then choose: it was sent / send it now."
    static func inFlightWords(tool: String, actionClass: ActionClass?) -> (past: String, verb: String, place: String) {
        let name = (actionClass?.rawValue ?? "") + " " + tool
        if name.contains("send") || name.contains("mail") || name.contains("message") { return ("sent", "Send", "Sent") }
        if name.contains("submit") { return ("submitted", "Submit", "the page") }
        return ("done", "Do", "the result")
    }

    /// `source` paths in a call's input that still exist where they were (the items of a batch
    /// that had not moved yet).
    static func remainingSources(_ input: JSON?) -> [String] {
        guard let input else { return [] }
        var out: [String] = []
        func walk(_ v: JSON) {
            switch v {
            case .object(let o):
                if let s = o["source"]?.stringValue, FileManager.default.fileExists(atPath: (s as NSString).expandingTildeInPath) {
                    out.append(s)
                }
                o.keys.sorted().forEach { walk(o[$0]!) }
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        walk(input)
        return out
    }

    static func describe(_ entry: UndoEntry) -> String {
        let short: (URL) -> String = { ($0.path as NSString).abbreviatingWithTildeInPath }
        switch entry {
        case .moved(let from, let to): return "moved \(short(from)) to \(short(to))"
        case .renamed(let from, let to): return "renamed \(short(from)) to \(to.lastPathComponent)"
        case .created(let url): return "created \(short(url))"
        case .downloaded(let url): return "downloaded \(short(url))"
        case .modifiedFile(let original, _): return "changed \(short(original)) (a backup was kept)"
        case .createdEvent: return "created a calendar event"
        case .createdReminder: return "created a reminder"
        case .createdReminderList: return "created a reminder list"
        case .createdNote: return "created a note"
        case .createdDraft: return "created a mail draft"
        case .createdContact: return "created a contact"
        case .other(let description, _): return description
        default: return "made a change"
        }
    }
}
