import Foundation
import QalmCore

/// Planning (PRD 4.3 "Plan"): one structured-output request to the planner with no acting tools
/// and no untrusted content, engine-side validation, the plan card, and re-planning with the
/// widening flow (PRD 4.4, 8.4).
extension AutopilotEngine {
    enum PlanAttempt {
        case plan(AutopilotPlan, [PlannedStep])
        case clarify([String])
        case failed(String)
        case halt
    }

    enum ReplanResult {
        case accepted
        /// The new plan needed more access and the user kept the old one.
        case kept
        case failed(String)
        case halt
    }

    /// Invalid plans sent back per planning conversation before the task fails (the once-only
    /// lower-rung send-back does not count).
    static let maxPlanRejections = 2
    static let maxClarificationRounds = 2

    /// Makes a plan and shows the plan card. False when the task ended.
    func planPhase(_ r: TaskRecord) async throws -> Bool {
        var clarificationRounds = 0
        while !r.stopped {
            let attempt = try await makePlan(r, done: [], failure: nil, allowClarifications: clarificationRounds < Self.maxClarificationRounds)
            if r.stopped { return false }
            switch attempt {
            case .halt:
                return false
            case .failed(let text):
                finalize(r, .failed, summary: text)
                return false
            case .clarify(let questions):
                clarificationRounds += 1
                let request = AutopilotPendingRequest(reason: .question, prompt: questions[0], details: Array(questions.dropFirst()),
                                                      requestKind: .clarification)
                let answer = await waitForUser(r, request, state: .awaitingUser(.question))
                if r.stopped { return false }
                switch answer {
                case .choice(let s), .text(let s):
                    r.taint.trust(s)
                    r.clarifications.append("\(questions[0]) The user answered: \(s)")
                case .approve, .rememberAndApprove, .grant:
                    r.clarifications.append("\(questions[0]) The user answered: yes")
                case .decline:
                    stop(r.id)
                    return false
                }
            case .plan(var plan, let planned):
                // PRD 8.4: commitments are pinned now, before any tool has read anything.
                await pinCommitments(r, &plan)
                if r.stopped { return false }
                install(r, plan, planned)
                let skip = env.settings.get(.autopilotSkipPlanCard) && r.steerText == nil
                    && plan.steps.allSatisfy { $0.tier == .directAPI && !$0.asksConfirmation }
                if skip {
                    r.approved = true
                    r.log.write("plan_approved", ["by": "setting"])
                    setActive(r)
                    return true
                }
                // A steer typed while it planned revises the plan before the card is shown.
                let steered = r.steerText != nil
                var answer = AutopilotAnswer.text(r.snapshot.instruction + "\n" + (r.steerText ?? ""))
                if !steered { answer = await waitForUser(r, nil, state: .awaitingStart) }
                r.steerText = nil
                if r.stopped { return false }
                switch answer {
                case .approve, .rememberAndApprove, .grant, .choice:
                    r.approved = true
                    r.log.write("plan_approved", ["by": "user"])
                    setActive(r)
                    return true
                case .text(let edited):
                    r.taint.trust(edited)
                    r.plan = nil
                    r.planned = []
                    r.snapshot.plan = nil
                    r.snapshot.instruction = edited
                    if !steered { r.clarifications = []; clarificationRounds = 0 }
                    setActive(r)
                case .decline:
                    stop(r.id)
                    return false
                }
            }
        }
        return false
    }

    func install(_ r: TaskRecord, _ plan: AutopilotPlan, _ planned: [PlannedStep]) {
        r.plan = plan
        r.planned = planned
        r.snapshot.plan = plan
        r.log.write("plan", ["plan": Self.planJSON(plan, planned)])
        checkpoint(r)
        publish()
    }

    /// One planning conversation (the planner model only): the request, then up to
    /// `maxPlanRejections` corrections when the engine rejects the plan.
    func makePlan(_ r: TaskRecord, done: [PlannedStep], failure: FailureRecord?, allowClarifications: Bool) async throws -> PlanAttempt {
        let roots = AutopilotRoots.resolved(env.settings.get(.autopilotAllowedRoots))
        let available = availableTools(r)
        var text = PlannerPrompt.request(
            instruction: r.snapshot.instruction, today: env.now(), roots: roots,
            capabilities: PlannerPrompt.capabilities(toolNames: available.map(\.name), visionAvailable: visionAvailable),
            firstID: done.count + 1,
            done: done.map { "\($0.step.id). \($0.step.title)" + (r.stepSummaries[$0.step.id].map { ": \($0)" } ?? "") },
            failure: failure?.text)
        if !r.clarifications.isEmpty {
            text += "\n\nClarifications from the user:\n" + r.clarifications.map { "- \($0)" }.joined(separator: "\n")
        }
        var messages: [JSON] = [["role": "user", "content": .string(text)]]
        var rejections = 0
        while true {
            let request = AutopilotModelRequest(purpose: .plan, system: PlannerPrompt.system, messages: messages,
                                                outputSchema: PlannerPrompt.schema)
            let turn = try await modelTurn(r, request)
            account(r, usage: turn.usage, purpose: .plan)
            r.log.write("plan_turn", ["stop_reason": .string(turn.stopReason), "version": .string(PlannerPrompt.version),
                                      "replan": .bool(failure != nil),
                                      "usage": Self.usageJSON(turn.usage), "cost_usd": .double(r.snapshot.costUSD)])
            if r.stopped { return .halt }
            if turn.stopReason == "refusal" {
                r.log.write("refusal", ["text": .string(turn.text)])
                return .failed("Claude declined to plan this task. Nothing was run.")
            }
            messages.append(["role": "assistant", "content": turn.rawContent])

            let rejection: String
            var counts = true
            switch PlanParser.parse(turn.text) {
            case .failure(let f):
                rejection = f.text
            case .success(let draft):
                if allowClarifications, failure == nil, !draft.clarifications.isEmpty {
                    r.log.write("clarify", ["questions": .array(draft.clarifications.map { .string($0) })])
                    return .clarify(draft.clarifications)
                }
                let validator = PlanValidator(
                    tools: Dictionary(available.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }),
                    visionAvailable: visionAvailable, hasDirectTools: { [weak self] in self?.hasDirectTools(for: $0) ?? false },
                    resolveApp: env.resolveApp, appName: { [weak self] in self?.appName($0) ?? $0 },
                    allowedRoots: roots, checkLowerRung: !r.lowerRungUsed && !(failure?.switchSurface ?? false))
                switch validator.validate(draft, done: done, revision: failure == nil ? 0 : (r.plan?.revision ?? 0) + 1) {
                case .success(let (plan, planned)):
                    return .plan(plan, planned)
                case .failure(.lowerRung(let t)):
                    r.lowerRungUsed = true
                    counts = false
                    rejection = t
                case .failure(.invalid(let t)):
                    rejection = t
                }
            }
            r.log.write("plan_rejected", ["reason": .string(rejection)])
            if counts {
                rejections += 1
                if rejections > Self.maxPlanRejections {
                    return .failed("A background task could not make a valid plan: \(rejection)")
                }
            }
            messages.append(["role": "user", "content": .string("The engine rejected this plan: \(rejection)\nSend a corrected plan.")])
        }
    }

    /// Returns the rest of the task to the planner with a structured failure (PRD 4.4). Verified
    /// and skipped steps are kept; a plan that needs more access asks first (the widening flow);
    /// at most `TaskRecord.maxReplans` per task.
    func replan(_ r: TaskRecord, _ failure: FailureRecord) async -> ReplanResult {
        guard r.replans < TaskRecord.maxReplans else { return .failed("it has already re-planned \(TaskRecord.maxReplans) times") }
        guard let current = r.plan else { return .failed("there is no plan") }
        r.replans += 1
        r.log.write("replan_requested", ["failure": failure.json, "replans": .int(Int64(r.replans))])
        let done = Array(r.planned.prefix { $0.step.status == .verified || $0.step.status == .skipped })
        setState(r, .planning)
        defer { if !r.stopped, r.state == .planning { setActive(r) } }
        let attempt: PlanAttempt
        do {
            attempt = try await makePlan(r, done: done, failure: failure, allowClarifications: false)
        } catch {
            if r.stopped { return .halt }
            r.log.write("replan_failed", ["error": .string(String(describing: error))])
            return .failed("the planner could not be reached")
        }
        if r.stopped { return .halt }
        switch attempt {
        case .halt: return .halt
        case .failed(let text): return .failed(text)
        case .clarify: return .failed("the planner asked a question")
        case .plan(var plan, let planned):
            // PRD 8.4: a re-plan may add, drop or reorder reads and local steps freely; anything
            // past the pinned commitments is a widening that asks, with provenance. No grant covers it.
            let pinned = current.commitments ?? current.scope.commitments ?? PlanCommitments()
            await resolveCommittedNames(r, plan.commitments)
            if r.stopped { return .halt }
            let pins = Commitments.widenings(pinned: pinned, oldSteps: current.steps, new: plan.commitments ?? PlanCommitments(),
                                             newSteps: plan.steps, trust: trust(r), provenance: { self.provenance(r, $0) })
            var widening = Self.widening(from: current.scope, to: plan.scope, appName: appName)
            for w in pins where !widening.contains(where: { w.line.hasPrefix($0) || $0.hasPrefix(w.line) }) { widening.append(w.text) }
            if !widening.isEmpty {
                let taintedValue = pins.contains(where: \.tainted)
                var details = widening
                if r.taint.isTainted { details.append("This task has read content from: \(r.taint.sources.joined(separator: ", ")).") }
                details.append("No grant covers a change of plan.")
                let request = AutopilotPendingRequest(reason: .outOfScope, prompt: "A background task wants to change the plan and needs more access.",
                                                      details: details, choices: ["Allow", "Keep the plan"],
                                                      tainted: r.taint.isTainted || taintedValue,
                                                      flaggedProvenance: pins.filter(\.tainted).map(\.text), requestKind: .widening)
                r.log.write("replan_widening", ["lines": .array(widening.map { .string($0) }), "tainted": .bool(taintedValue)])
                let answer = await waitForUser(r, request, state: .awaitingUser(.outOfScope))
                if r.stopped { return .halt }
                guard Self.isYes(answer, yes: "Allow") else {
                    r.log.write("replan_kept")
                    return .kept
                }
                plan.commitments = Commitments.merged(pinned, plan.commitments ?? PlanCommitments())
            } else {
                plan.commitments = pinned
            }
            plan.scope.commitments = plan.commitments
            let replaced = Set(r.planned.dropFirst(done.count).map(\.step.id))
            r.blackboard.remove(producedBy: replaced)
            for id in replaced { r.heldConditions[id] = nil; r.stepSummaries[id] = nil; r.journalStart[id] = nil }
            saveBlackboard(r)
            install(r, plan, planned)
            r.log.write("replanned", ["revision": .int(Int64(plan.revision))])
            return .accepted
        }
    }

    /// Registered tools and this task's engine tools, without control tools.
    func availableTools(_ r: TaskRecord) -> [any AutopilotTool] {
        var out: [any AutopilotTool] = []
        var names: Set<String> = []
        for tool in env.tools.tools where !Prompts.controlToolNames.contains(tool.name) && !names.contains(tool.name) {
            if tool.tier == .vision && !visionAvailable { continue }
            out.append(tool)
            names.insert(tool.name)
        }
        for tool in r.engineToolList where !names.contains(tool.name) {
            out.append(tool)
            names.insert(tool.name)
        }
        return out
    }

    func hasDirectTools(for app: String) -> Bool {
        let prefixes = CallInspector.prefixApps.filter { $0.1 == app }.map(\.0)
            + ((app == "com.apple.Music" || app == "com.spotify.client") ? ["music_"] : [])
        return env.tools.tools.contains { tool in prefixes.contains { tool.name.hasPrefix($0) } }
    }

    static func widening(from old: AutopilotScope, to new: AutopilotScope, appName: (String) -> String) -> [String] {
        var lines: [String] = []
        for app in new.apps.subtracting(old.apps).sorted() { lines.append("New app: \(appName(app))") }
        if !old.folders.isEmpty {
            for folder in new.folders where !old.folders.contains(where: { PolicyGate.isInside(folder, $0) }) {
                lines.append("New folder: \((folder.path as NSString).abbreviatingWithTildeInPath)")
            }
        }
        for site in new.sites.subtracting(old.sites).sorted() { lines.append("New site: \(site)") }
        if new.maxEffect > old.maxEffect { lines.append("Higher effect class: \(PolicyGate.describe(new.maxEffect))") }
        return lines
    }

    static func planJSON(_ plan: AutopilotPlan, _ planned: [PlannedStep] = []) -> JSON {
        ["steps": .array(plan.steps.enumerated().map { i, s in
            var o: [String: JSON] = [
                "id": .int(Int64(s.id)), "title": .string(s.title), "app": s.app.map { .string($0) } ?? .null,
                "tier": .int(Int64(s.tier.rawValue)), "surface": .string(s.surface.rawValue), "effect": .string(s.effect.rawValue),
                "asks": .bool(s.asksConfirmation), "action_class": s.actionClass.map { .string($0.rawValue) } ?? .null,
                "depends_on": .array(s.dependsOn.map { .int(Int64($0)) }),
                "postcondition": s.postcondition.map(PostconditionJSON.json) ?? .null,
            ]
            if planned.indices.contains(i) {
                o["toolset"] = .string(planned[i].toolset)
                o["produces"] = .array(planned[i].produces.map { .string($0) })
            }
            return .object(o)
        }),
         "apps": .array(plan.scope.apps.sorted().map { .string($0) }),
         "folders": .array(plan.scope.folders.map { .string($0.path) }),
         "max_effect": .string(plan.scope.maxEffect.rawValue),
         "assumptions": .array(plan.assumptions.map { .string($0) }),
         "budget": .string(plan.budgetProfile), "revision": .int(Int64(plan.revision))]
    }
}
