import Foundation
import QalmCore

/// Step conversations (PRD 4.3 "Act", 4.6), recovery (6.3), the detectors (6.4) and the goal
/// check (4.3 "Goal check").
extension AutopilotEngine {
    /// Read-only calls in one turn run in parallel, at most this many at once (PRD 4.3).
    static let maxParallelReads = 4
    /// Burn without progress: this share of the task's cost budget with no step verified (6.4).
    static let burnShare = 0.3

    struct IndexedResult: Sendable {
        var index: Int
        var result: EngineToolResult
    }

    struct ParallelJob: Sendable {
        var index: Int
        var tool: any AutopilotTool
        var input: JSON
        var context: AutopilotToolCallContext
    }

    nonisolated static func runJobs(_ jobs: [ParallelJob]) async -> [Int: EngineToolResult] {
        await withTaskGroup(of: IndexedResult.self) { group in
            for job in jobs {
                group.addTask { IndexedResult(index: job.index, result: EngineToolResult(output: await job.tool.run(input: job.input, scope: job.context))) }
            }
            var collected: [Int: EngineToolResult] = [:]
            for await item in group { collected[item.index] = item.result }
            return collected
        }
    }

    enum Recovery {
        case ended(StepConversation.End)
        /// Go on in the same conversation; the text is an operator note.
        case continueWith(String)
    }

    // MARK: - One step

    func runStep(_ r: TaskRecord, _ index: Int, resume: ResumeBrief? = nil) async throws -> StepConversation.End {
        let convo = openConversation(r, index, resume: resume)
        r.conversation = convo
        r.journalStart[convo.stepID] = convo.journalStart
        r.conversationCount[convo.stepID] = convo.attempt
        defer {
            persistConversation(r, convo)
            r.conversation = nil
        }
        setStepStatus(r, index, .running)
        r.snapshot.currentStep = index + 1
        r.snapshot.currentActivity = r.planned[index].step.title
        r.snapshot.surface = r.planned[index].step.surface
        publish()
        r.log.write("step_start", ["step": .int(Int64(convo.stepID)), "toolset": .string(convo.toolset),
                                   "tools": .array(convo.tools.compactMap { $0["name"] }), "allowance": .int(Int64(convo.allowance)),
                                   "attempt": .int(Int64(convo.attempt)), "resumed": .bool(convo.resumed)])

        // PRD 4.9 rule 3: an idempotent call that was in flight runs again first (or a
        // non-idempotent one the user chose to send again); its result goes into the brief.
        if let call = resume?.rerun {
            r.log.write("resume_rerun", ["step": .int(Int64(convo.stepID)), "tool": .string(call.name)])
            switch await handle(call, convo, r) {
            case .halt:
                return .halt
            case .result(let text, let isError, _):
                let brief = convo.messages[0]["content"]?.stringValue ?? ""
                convo.messages[0] = ["role": "user", "content": .string(brief + "\n\nThe call in flight when qalm quit was run again"
                                        + (isError ? " and failed: " : ": ") + AuditLog.truncated(text, limit: 1_500))]
            }
            if let end = convo.end { return end }
        }

        while true {
            await holdIfPaused(r)
            if r.stopped || r.state.isFinished { return .halt }
            if let end = await applySteer(r, convo) { return end }
            guard await checkBudgets(r), await checkBurn(r) else { return .halt }
            if r.stopped { return .halt }

            persistConversation(r, convo)
            let turn = try await actorTurn(r, convo)
            persistConversation(r, convo)
            if r.stopped { return .halt }

            switch turn.stopReason {
            case "refusal":
                r.log.write("refusal", ["text": .string(turn.text)])
                finalize(r, .failed, summary: "Claude declined this task. Nothing from that turn was run.")
                return .halt
            case "pause_turn":
                convo.pauseTurns += 1
                if convo.pauseTurns > Self.maxPauseTurnContinuations {
                    finalize(r, .failed, summary: "The model kept pausing its turn; a background task gave up.")
                    return .halt
                }
                continue
            default:
                break
            }

            if turn.toolCalls.isEmpty {
                if turn.stopReason == "max_tokens", !convo.continuedAfterMaxTokens {
                    convo.continuedAfterMaxTokens = true
                    convo.messages.append(["role": "user", "content": "Your response was cut off. Continue, more briefly."])
                    continue
                }
                // A text-only turn claims the step is done; the step's check decides.
                switch await claimDone(r, convo, summary: turn.text, outputs: [], finishing: nil) {
                case .halt: return .halt
                case .result(let text, _, _):
                    if let end = convo.end { return end }
                    convo.messages.append(["role": "user", "content": .string(text)])
                }
            } else {
                guard let results = await runCalls(turn, convo, r) else { return .halt }
                if r.stopped || r.state.isFinished { return .halt }
                convo.messages.append(["role": "user", "content": .array(results)])
                if turn.toolCalls.contains(where: { !Prompts.controlToolNames.contains($0.name) }) {
                    r.snapshot.toolRounds += 1
                    checkpoint(r)
                    publish()
                }
            }
            if let end = convo.end { return end }
            if let failure = convo.pendingFailure {
                convo.pendingFailure = nil
                convo.pendingNote = nil
                switch await recover(r, convo, failure) {
                case .ended(let end): return end
                case .continueWith(let note): convo.messages.append(MessagesRequest.systemMessage(note))
                }
            } else if let note = convo.pendingNote {
                convo.pendingNote = nil
                convo.messages.append(MessagesRequest.systemMessage(note))
            }
        }
    }

    /// A fresh conversation: the frozen system prompt, the step's tool-set profile in its fixed
    /// order plus the control tools, and the step brief with only the blackboard values of the
    /// steps it depends on.
    func openConversation(_ r: TaskRecord, _ index: Int, resume: ResumeBrief? = nil) -> StepConversation {
        let planned = r.planned[index]
        var defs: [JSON] = []
        var names: Set<String> = []
        for tool in availableTools(r) where Toolsets.contains(planned.toolset, tool: tool.name) && !names.contains(tool.name) {
            defs.append(tool.definition)
            names.insert(tool.name)
        }
        defs += Prompts.controlTools
        let earlier = r.planned.prefix(index).map { p -> String in
            let status = p.step.status == .skipped ? " (skipped)" : ""
            return "\(p.step.id). \(p.step.title)\(status)" + (r.stepSummaries[p.step.id].map { ": \($0)" } ?? "")
        }
        let allowance = Toolsets.allowance(toolset: planned.toolset, surface: planned.step.surface)
        var brief = Prompts.stepBrief(instruction: r.snapshot.instruction, step: planned, total: r.planned.count, earlier: earlier,
                                      values: r.blackboard.values(producedBy: Set(planned.step.dependsOn)),
                                      allowance: allowance, today: env.now())
        if let resume {
            // PRD 4.9 rule 4: a fresh conversation with the step's progress so far; the old one is
            // kept on disk and never resent.
            brief += "\n\nqalm quit while this step was running, and this is a fresh start of it. What happened before:\n"
                + resume.lines.joined(separator: "\n")
                + "\nRe-observe the current state first and do only what is left. Never repeat a change that already landed."
        }
        let attempt = (r.conversationCount[planned.step.id] ?? 0) + 1
        let journalStart = resume != nil ? (r.journalStart[planned.step.id] ?? r.journal.entries.count) : r.journal.entries.count
        return StepConversation(index: index, stepID: planned.step.id, toolset: planned.toolset, tools: defs,
                                offered: names.union(Prompts.controlToolNames), brief: brief, allowance: allowance,
                                journalStart: min(journalStart, r.journal.entries.count), attempt: attempt, resumed: resume != nil)
    }

    private func actorTurn(_ r: TaskRecord, _ convo: StepConversation) async throws -> AutopilotModelTurn {
        let request = AutopilotModelRequest(purpose: .act, system: r.actSystem, messages: convo.messages, tools: convo.tools)
        let turn = try await modelTurn(r, request)
        account(r, usage: turn.usage, purpose: .act)
        convo.turns += 1
        let u = turn.usage
        if convo.turns > 1 {
            r.cacheReadTokens += u.cacheReadInputTokens
            r.cachePromptTokens += u.inputTokens + u.cacheReadInputTokens + u.cacheCreationInputTokens
            if r.cachePromptTokens > 0 { r.snapshot.cacheHitRate = Double(r.cacheReadTokens) / Double(r.cachePromptTokens) }
        }
        convo.messages.append(["role": "assistant", "content": turn.rawContent])
        r.log.write("model_turn", ["stop_reason": .string(turn.stopReason), "text": .string(AuditLog.truncated(turn.text)),
                                   "tool_calls": .array(turn.toolCalls.map { .string($0.name) }), "step": .int(Int64(convo.stepID)),
                                   "turn": .int(Int64(convo.turns)), "usage": Self.usageJSON(u),
                                   "cache_read_input_tokens": .int(Int64(u.cacheReadInputTokens)),
                                   "cost_usd": .double(r.snapshot.costUSD)])
        return turn
    }

    // MARK: - Calls of one turn

    /// Every call of a turn, in order; consecutive read-only calls run in parallel (up to 4).
    /// Nil when the task halted.
    private func runCalls(_ turn: AutopilotModelTurn, _ convo: StepConversation, _ r: TaskRecord) async -> [JSON]? {
        let calls = turn.toolCalls
        var results: [JSON] = []
        var i = 0
        while i < calls.count {
            if r.stopped || r.state.isFinished { return nil }
            let call = calls[i]
            if turn.stopReason == "max_tokens" {
                results.append(Self.resultBlock(call.id, "The response was cut off (max_tokens), so this call was not run. Retry with a shorter input.", isError: true, image: nil))
                i += 1
                continue
            }
            if convo.end != nil || convo.pendingFailure != nil {
                results.append(Self.resultBlock(call.id, "Not run: this step ended before this call.", isError: true, image: nil))
                i += 1
                continue
            }
            var batch: [AutopilotToolCall] = []
            while i + batch.count < calls.count, batch.count < Self.maxParallelReads, isParallelRead(calls[i + batch.count], convo, r) {
                batch.append(calls[i + batch.count])
            }
            if batch.count >= 2, convo.actions + batch.count <= convo.allowance {
                guard let outcomes = await runParallel(batch, convo, r) else { return nil }
                for (call, outcome) in zip(batch, outcomes) {
                    guard case .result(let text, let isError, let image) = outcome else { return nil }
                    results.append(Self.resultBlock(call.id, text, isError: isError, image: image))
                }
                i += batch.count
                continue
            }
            switch await handle(call, convo, r) {
            case .halt: return nil
            case .result(let text, let isError, let image): results.append(Self.resultBlock(call.id, text, isError: isError, image: image))
            }
            i += 1
        }
        return results
    }

    /// A registered tool whose class for this input is read and that declares itself parallel-safe.
    private func isParallelRead(_ call: AutopilotToolCall, _ convo: StepConversation, _ r: TaskRecord) -> Bool {
        guard convo.offered.contains(call.name), !Prompts.controlToolNames.contains(call.name), r.engineTools[call.name] == nil,
              let input = call.input, let tool = env.tools.tool(named: call.name) else { return false }
        return tool.parallelSafe && max(tool.effect, tool.effect(for: input)) == .read
    }

    /// Prepares each call in order (the gate may ask), runs the ready ones concurrently, then
    /// completes them in order. Nil when the task halted.
    private func runParallel(_ calls: [AutopilotToolCall], _ convo: StepConversation, _ r: TaskRecord) async -> [CallOutcome]? {
        var outcomes: [CallOutcome?] = Array(repeating: nil, count: calls.count)
        var ready: [(Int, ReadyCall)] = []
        for (i, call) in calls.enumerated() {
            convo.actions += 1
            switch await prepareCall(call, call.input ?? [:], r) {
            case .done(.halt): return nil
            case .done(let outcome): outcomes[i] = outcome
            case .ready(let call): ready.append((i, call))
            }
        }
        if r.stopped { return nil }
        let started = env.now()
        var results: [Int: EngineToolResult] = [:]
        var intents = false
        if ready.count == 1 || ready.contains(where: { $0.1.effect != .read }) {
            for (i, call) in ready {
                if r.stopped { return nil }
                if call.effect >= .localReversible {
                    writeIntent(r, convo, call)
                    intents = true
                }
                results[i] = await executeCall(call, r)
            }
        } else {
            r.log.write("parallel", ["step": .int(Int64(convo.stepID)), "tools": .array(ready.map { .string($0.1.call.name) })])
            // Only registered tools reach here (engine tools never run in parallel).
            var jobs: [ParallelJob] = []
            for (i, call) in ready {
                advanceStep(r, apps: call.apps, tier: call.tool.tier, activity: call.describe)
                jobs.append(ParallelJob(index: i, tool: call.tool, input: call.input,
                                        context: AutopilotToolCallContext(taskID: r.id, scope: call.scope, journal: r.journal,
                                                                          originApp: r.originApp)))
            }
            results = await Self.runJobs(jobs)
        }
        if r.stopped { return nil }
        let ms = env.now().timeIntervalSince(started) * 1000
        for (i, call) in ready {
            guard let result = results[i] else { return nil }
            let outcome = await completeCall(call, result, ms: ms, convo, r)
            if case .halt = outcome { return nil }
            outcomes[i] = outcome
        }
        if intents { clearIntent(r) }
        return outcomes.map { $0 ?? .error("Not run.") }
    }

    func handle(_ call: AutopilotToolCall, _ convo: StepConversation, _ r: TaskRecord) async -> CallOutcome {
        guard let input = call.input else {
            r.log.write("tool_call", ["name": .string(call.name), "error": "INVALID_JSON"])
            return .error("INVALID_JSON: the input was not a JSON object. Send the call again with valid JSON.")
        }
        guard convo.offered.contains(call.name) else {
            r.log.write("tool_call", ["name": .string(call.name), "error": "unknown tool"])
            return .error("There is no tool named \(call.name) in this step's tool set (\(convo.toolset)).")
        }
        switch call.name {
        case "step_done":
            return await claimDone(r, convo, summary: input["summary"]?.stringValue ?? "", outputs: input["outputs"]?.arrayValue ?? [],
                                   finishing: nil)
        case "finish":
            let outcome = AutopilotOutcome(rawValue: input["outcome"]?.stringValue ?? "") ?? .succeeded
            let summary = input["summary"]?.stringValue ?? "Done."
            let links = input["result_links"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return await claimDone(r, convo, summary: summary, outputs: [],
                                   finishing: (outcome == .stopped || outcome == .interrupted ? .partial : outcome, links))
        case "ask_user":
            return await handleAskUser(input, r)
        case "handoff":
            return await handleHandoffTool(input, r)
        case "request_replan":
            return await handleRequestReplan(input, convo, r)
        default:
            if convo.actions >= convo.allowance {
                if convo.pendingFailure == nil {
                    r.log.write("stall", ["step": .int(Int64(convo.stepID)), "kind": .string(StallDetector.Stall.stepOverrun.rawValue)])
                    convo.pendingFailure = FailureRecord(failureClass: .stall, step: convo.stepID, stepTitle: r.planned[convo.index].step.title,
                                                         detail: "The step was stopped because \(StallDetector.Stall.stepOverrun.reason) (\(convo.allowance) calls).")
                }
                return .error("Not run: this step's action allowance (\(convo.allowance) calls) is used up.")
            }
            convo.actions += 1
            return await handleTool(call, input, convo, r)
        }
    }

    // MARK: - Control tools

    /// `step_done`, `finish` and a text-only turn: write the declared outputs, then verify the
    /// step. The claim counts for nothing; the check decides.
    private func claimDone(_ r: TaskRecord, _ convo: StepConversation, summary: String, outputs: [JSON],
                           finishing: (outcome: AutopilotOutcome, links: [String])?) async -> CallOutcome {
        let spec = r.planned[convo.index]
        if let finishing, finishing.outcome != .succeeded {
            r.log.write("step_end", ["step": .int(Int64(convo.stepID)), "claim": .string(finishing.outcome.rawValue)])
            convo.end = .finished(finishing.outcome, summary, finishing.links)
            return .ok("Finished.")
        }
        var ignored: [String] = []
        for raw in outputs {
            guard let key = raw["key"]?.stringValue, let value = raw["value"] else { continue }
            guard spec.produces.contains(key) else { ignored.append(key); continue }
            // Labels propagate through steps (PRD 8.5): the value's own provenance, plus the
            // private sources the task read when it holds none from the user.
            let trust = trust(r)
            var taint: Set<TaintLabel> = []
            for text in TaintTracker.strings(in: value) where !text.isEmpty {
                taint.formUnion(r.taint.labels(of: text, isTrusted: { trust.isTrustedAddress($0) }))
            }
            if taint.isEmpty { taint = [TaintLabel(kind: r.taint.isTainted ? .privateData : .trusted)] }
            if !taint.contains(where: { $0.kind == .untrusted || $0.kind == .user }), let source = r.taint.privateSources.first {
                taint.insert(TaintLabel(kind: .privateData, source: source))
            }
            r.blackboard.write(key, value, step: convo.stepID, taint: taint)
        }
        r.log.write("step_done", ["step": .int(Int64(convo.stepID)), "summary": .string(AuditLog.truncated(summary, limit: 300)),
                                  "outputs": .array(r.blackboard.values(producedBy: [convo.stepID]).map { .string($0.key) }),
                                  "ignored": .array(ignored.map { .string($0) })])
        let ignoredNote = ignored.isEmpty ? "" : " Ignored undeclared outputs: \(ignored.joined(separator: ", "))."
        switch await verifyStep(r, convo) {
        case .halt:
            return .halt
        case .verified(let evidence):
            let line = summary.isEmpty ? spec.step.title : summary
            convo.end = finishing.map { .finished(.succeeded, line, $0.links) } ?? .verified(line)
            r.log.write("step_verified", ["step": .int(Int64(convo.stepID)), "evidence": .string(evidence)])
            return .ok("Verified: \(evidence).\(ignoredNote)")
        case .retry(let text):
            return .error(text)
        case .failed(let evidence):
            return await wrongEffect(r, convo, evidence: evidence)
        }
    }

    private func handleAskUser(_ input: JSON, _ r: TaskRecord) async -> CallOutcome {
        let question = input["question"]?.stringValue ?? "A background task has a question."
        let choices = input["choices"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let request = AutopilotPendingRequest(reason: .question, prompt: question, choices: choices, tainted: r.taint.isTainted,
                                              requestKind: .clarification)
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .halt }
        switch answer {
        case .choice(let s):
            // A picked choice answers the question, but its text is the model's: it adds nothing
            // (no domain, address or token) to the user's words.
            return .ok("The user answered: \(s)")
        case .text(let s):
            r.taint.trust(s)
            checkpoint(r)
            return .ok("The user answered: \(s)")
        case .approve: return .ok("The user answered: yes.")
        case .rememberAndApprove, .grant: return .ok("The user answered: yes, and asked to remember it.")
        case .decline: return .ok("The user did not answer. Do without it, or finish.")
        }
    }

    private func handleRequestReplan(_ input: JSON, _ convo: StepConversation, _ r: TaskRecord) async -> CallOutcome {
        let reason = input["reason"]?.stringValue ?? "The step cannot be done as planned."
        let failure = FailureRecord(failureClass: .actorRequest, step: convo.stepID, stepTitle: r.planned[convo.index].step.title,
                                    detail: AuditLog.truncated(reason, limit: 500))
        switch await replan(r, failure) {
        case .halt:
            return .halt
        case .accepted:
            convo.end = .replanned
            return .ok("A new plan replaces the rest of the task.")
        case .kept:
            return .error("The user kept the original plan. Work within it.")
        case .failed(let why):
            return .error("No new plan: \(why). Finish this step within the plan, or call finish with outcome partial.")
        }
    }

    // MARK: - Recovery

    /// A forced re-plan (a stall, a second wrong effect, a second grounding miss). One forced
    /// re-plan per stall; a second stall in the same step, or no re-plan left, asks the user.
    func recover(_ r: TaskRecord, _ convo: StepConversation, _ failure: FailureRecord) async -> Recovery {
        r.log.write("recovery", ["class": .string(failure.failureClass.rawValue), "step": .int(Int64(convo.stepID)),
                                 "action": "replan", "detail": .string(failure.detail)])
        if failure.failureClass == .stall {
            r.stallsByStep[convo.index, default: 0] += 1
            if r.stallsByStep[convo.index, default: 0] > 1 {
                return await askStuck(r, convo, reason: failure.detail)
            }
        }
        switch await replan(r, failure) {
        case .halt:
            return .ended(.halt)
        case .accepted:
            return .ended(.replanned)
        case .kept:
            convo.detector.reset()
            return .continueWith("Operator note: the user kept the original plan. \(failure.detail) Re-observe the current state and finish this step another way within the plan.")
        case .failed(let why):
            r.log.write("replan_unavailable", ["reason": .string(why)])
            return await askStuck(r, convo, reason: failure.detail)
        }
    }

    /// PRD 6.5: the step cannot go on by itself; the user chooses.
    private func askStuck(_ r: TaskRecord, _ convo: StepConversation, reason: String) async -> Recovery {
        let title = r.planned[convo.index].step.title
        let request = AutopilotPendingRequest(reason: .question, prompt: "A background task is stuck on \u{201C}\(title)\u{201D}.",
                                              details: [reason], choices: ["Try again", "Skip it", "Stop"], tainted: r.taint.isTainted)
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .ended(.halt) }
        switch answer {
        case .choice("Try again"), .approve:
            convo.detector.reset()
            convo.actions = 0
            convo.wrongEffects = 0
            convo.groundingMisses = 0
            return .continueWith("Operator note: the user asked you to try this step once more. \(reason) Re-observe the current state first and take a different approach.")
        case .choice("Skip it"):
            return .ended(.skipped)
        default:
            stop(r.id)
            return .ended(.halt)
        }
    }

    /// PRD 6.4 "Burn without progress": 30% of the cost budget spent and no step verified pauses
    /// and asks, once per task. False when the task ended.
    func checkBurn(_ r: TaskRecord) async -> Bool {
        guard !r.burnAsked, r.snapshot.costUSD >= Self.burnShare * r.maxUSD,
              !r.planned.contains(where: { $0.step.status == .verified }) else { return true }
        r.burnAsked = true
        r.log.write("stall", ["kind": "burnWithoutProgress", "cost_usd": .double(r.snapshot.costUSD)])
        let detail = String(format: "It has cost $%.2f of its $%.2f budget and no step is verified yet.", r.snapshot.costUSD, r.maxUSD)
        let request = AutopilotPendingRequest(reason: .budget, prompt: "A background task has not finished a step yet. Continue?",
                                              details: [detail], choices: ["Continue", "Stop"])
        let answer = await waitForUser(r, request, state: .awaitingUser(.budget))
        if r.stopped { return false }
        guard Self.isYes(answer, yes: "Continue") else {
            finalize(r, .partial, summary: "Paused without progress (\(detail)) and stopped by you.")
            return false
        }
        return true
    }

    // MARK: - Goal check

    /// After the last step (PRD 4.3 "Goal check"): the post-conditions of changing steps are
    /// re-checked once (state may have drifted), then one verifier call judges the result against
    /// the user's own words. Only then is the outcome `succeeded`.
    func goalCheck(_ r: TaskRecord, summary: String, links: [String]) async {
        // A dry run changed nothing, so there is nothing to re-read: its report is the result.
        if r.overlay != nil {
            r.log.write("goal_check", ["mode": "dry_run"])
            finalize(r, r.userSkipped ? .partial : .succeeded, summary: summary, links: links)
            return
        }
        r.snapshot.currentActivity = "Checking the result"
        publish()
        let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax, blackboard: r.blackboard.plain)
        var drift: [String] = []
        var rechecked: [String] = []
        for planned in r.planned where planned.step.status == .verified && planned.step.effect >= .localReversible {
            var conditions = r.heldConditions[planned.step.id] ?? []
            if let planned = planned.step.postcondition, planned.isDeterministic,
               let resolved = PostconditionJSON.resolve(planned, blackboard: r.blackboard.plain) {
                conditions.append(resolved)
            }
            for condition in conditions where !condition.kinds.contains("blackboardHas") {
                let found = await checker.evaluate(condition)
                if r.stopped { return }
                switch found {
                case .holds(let why): rechecked.append("Step \(planned.step.id): \(why)")
                case .fails(let why): drift.append("Step \(planned.step.id) (\(planned.step.title)): \(why)")
                case .unknown(let why): rechecked.append("Step \(planned.step.id): could not re-read (\(why))")
                }
            }
        }
        r.log.write("goal_check", ["mode": "recheck", "drift": .array(drift.map { .string($0) }),
                                   "rechecked": .int(Int64(rechecked.count))])
        if !drift.isEmpty {
            finalize(r, .partial, summary: "\(summary)\nThe final check found that something changed afterwards: \(drift.joined(separator: "; "))",
                     links: links)
            return
        }

        var material = r.planned.map { p -> String in
            "\(p.step.id). \(p.step.title) [\(p.step.status.rawValue)]" + (r.stepSummaries[p.step.id].map { ": \($0)" } ?? "")
        }
        material += rechecked
        for key in r.blackboard.order {
            if let value = r.blackboard[key] { material.append("Value \(key): \(value.value.stringValue ?? value.value.encodedString)") }
        }
        let allLinks = Array(NSOrderedSet(array: r.snapshot.resultLinks + links)) as? [String] ?? links
        if !allLinks.isEmpty { material.append("Results: \(allLinks.joined(separator: ", "))") }
        let result = await independentVerdict(r, goal: "The user asked: \(r.snapshot.instruction)",
                                              material: AuditLog.truncated(material.joined(separator: "\n")))
        if r.stopped { return }
        r.log.write("goal_check", ["mode": "verifier", "verified": .bool(result.isVerified)])
        let outcome: AutopilotOutcome = r.userSkipped ? .partial : .succeeded
        switch result {
        case .verified:
            finalize(r, outcome, summary: summary, links: links)
        case .failed(let evidence, let missing):
            let why = missing.isEmpty ? evidence : "\(evidence) (missing: \(missing.joined(separator: ", ")))"
            finalize(r, .partial, summary: "\(summary)\nThe final check found the task incomplete: \(why)", links: links)
        case .unverified(let reason):
            let request = AutopilotPendingRequest(reason: .question, prompt: "A background task could not confirm the whole task is done. Check it, then choose.",
                                                  details: ["Why: \(reason)", summary], choices: ["It worked", "Not done"],
                                                  tainted: r.taint.isTainted, requestKind: .unverified)
            let answer = await waitForUser(r, request, state: .awaitingUser(.question))
            if r.stopped { return }
            if Self.isYes(answer, yes: "It worked") {
                r.log.write("goal_check", ["mode": "user", "verified": true])
                finalize(r, outcome, summary: summary, links: links)
            } else {
                finalize(r, .partial, summary: "\(summary)\nNot confirmed: \(reason)", links: links)
            }
        }
    }
}
