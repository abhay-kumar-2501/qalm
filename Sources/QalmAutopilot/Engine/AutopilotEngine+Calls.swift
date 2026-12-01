import Foundation
import QalmCore

/// Handling one tool call: control tools, the policy gate, confirmations, running, the
/// credential filter, taint, the injection scanner and verification.
extension AutopilotEngine {
    func handle(_ call: AutopilotToolCall, _ r: TaskRecord) async -> CallOutcome {
        guard let input = call.input else {
            r.log.write("tool_call", ["name": .string(call.name), "error": "INVALID_JSON"])
            return .error("INVALID_JSON: the input was not a JSON object. Send the call again with valid JSON.")
        }
        guard r.offeredTools.contains(call.name) else {
            r.log.write("tool_call", ["name": .string(call.name), "error": "unknown tool"])
            return .error("There is no tool named \(call.name).")
        }
        switch call.name {
        case "plan_update": return await handlePlanUpdate(input, r)
        case "ask_user": return await handleAskUser(input, r)
        case "finish": return handleFinish(input, r)
        default: return await handleTool(call, input, r)
        }
    }

    // MARK: - Control tools

    private func handlePlanUpdate(_ input: JSON, _ r: TaskRecord) async -> CallOutcome {
        let plan: AutopilotPlan
        switch parsePlan(input, r) {
        case .failure(let message):
            r.log.write("plan_rejected", ["reason": .string(message.text)])
            return .error(message.text)
        case .success(let parsed):
            plan = parsed
        }
        r.log.write("plan", ["plan": Self.planJSON(plan)])

        if !r.approved {
            r.plan = plan
            r.snapshot.plan = plan
            r.stepPointer = 0
            let skip = env.settings.get(.autopilotSkipPlanCard)
                && plan.steps.allSatisfy { $0.tier == .directAPI && !$0.asksConfirmation }
            if skip {
                r.approved = true
                r.log.write("plan_approved", ["by": "setting"])
                setActive(r)
                return .ok("The plan is approved. Carry it out now, step by step.")
            }
            let answer = await waitForUser(r, nil, state: .awaitingStart)
            if r.stopped { return .halt }
            switch answer {
            case .approve, .rememberAndApprove, .grant, .choice:
                r.approved = true
                r.log.write("plan_approved", ["by": "user"])
                setActive(r)
                return .ok("The user approved the plan. Carry it out now, step by step.")
            case .text(let edited):
                r.taint.trust(edited)
                r.plan = nil
                r.snapshot.plan = nil
                r.snapshot.instruction = edited
                setActive(r)
                return .ok("The user changed the task to: \(edited)\nCall plan_update with a new plan for it.")
            case .decline:
                stop(r.id)
                return .halt
            }
        }

        // A revision while running: a narrower or equal scope is accepted, a wider one asks.
        guard let current = r.plan else { return .error("No plan.") }
        let widening = Self.widening(from: current.scope, to: plan.scope, appName: appName)
        if !widening.isEmpty {
            let request = AutopilotPendingRequest(reason: .outOfScope, prompt: "Autopilot wants to change the plan and needs more access.",
                                                  details: widening, choices: ["Allow", "Keep the plan"],
                                                  tainted: r.taint.isTainted)
            let answer = await waitForUser(r, request, state: .awaitingUser(.outOfScope))
            if r.stopped { return .halt }
            guard Self.isYes(answer, yes: "Allow") else {
                return .error("The user kept the original plan. Work within it.")
            }
        }
        r.plan = plan
        r.snapshot.plan = plan
        r.stepPointer = 0
        publish()
        return .ok("Plan updated.")
    }

    private func handleAskUser(_ input: JSON, _ r: TaskRecord) async -> CallOutcome {
        let question = input["question"]?.stringValue ?? "Autopilot has a question."
        let choices = input["choices"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let request = AutopilotPendingRequest(reason: .question, prompt: question, choices: choices, tainted: r.taint.isTainted)
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .halt }
        switch answer {
        case .choice(let s), .text(let s):
            r.taint.trust(s)
            return .ok("The user answered: \(s)")
        case .approve: return .ok("The user answered: yes.")
        case .rememberAndApprove, .grant: return .ok("The user answered: yes, and asked to remember it.")
        case .decline: return .ok("The user did not answer. Do without it, or finish.")
        }
    }

    private func handleFinish(_ input: JSON, _ r: TaskRecord) -> CallOutcome {
        let outcome = AutopilotOutcome(rawValue: input["outcome"]?.stringValue ?? "") ?? .succeeded
        let summary = input["summary"]?.stringValue ?? "Done."
        let links = input["result_links"]?.arrayValue?.compactMap(\.stringValue) ?? []
        r.finishedByTool = (outcome == .stopped || outcome == .interrupted ? .partial : outcome, summary, links)
        return .ok("Finished.")
    }

    struct PlanError: Error { let text: String }

    private func parsePlan(_ input: JSON, _ r: TaskRecord) -> Result<AutopilotPlan, PlanError> {
        guard let rawSteps = input["steps"]?.arrayValue, !rawSteps.isEmpty else {
            return .failure(PlanError(text: "The plan needs at least one step."))
        }
        guard rawSteps.count <= AutopilotPlan.maxSteps else {
            return .failure(PlanError(text: "The plan has \(rawSteps.count) steps; at most \(AutopilotPlan.maxSteps) are allowed. Merge steps."))
        }
        let roots = AutopilotRoots.resolved(env.settings.get(.autopilotAllowedRoots))
        let rootScope = AutopilotScope(allowedRoots: roots)
        var steps: [AutopilotPlanStep] = []
        var apps = Set<String>()
        for (index, raw) in rawSteps.enumerated() {
            let title = raw["title"]?.stringValue ?? "Step \(index + 1)"
            let app = raw["app"]?.stringValue.flatMap { $0.isEmpty ? nil : (env.resolveApp($0) ?? $0) }
            let tier = AutopilotTier(rawValue: raw["tier"]?.intValue ?? 1) ?? .directAPI
            let effect = ToolEffect(rawValue: raw["effect"]?.stringValue ?? "") ?? .read
            if tier == .vision && !visionAvailable {
                return .failure(PlanError(text: "Step \(index + 1) uses screenshots, which are not available (Screen Recording is off or screenshots are disabled). Plan without them."))
            }
            if tier > .directAPI, let app, hasDirectTools(for: app), !r.tierReplanUsed {
                r.tierReplanUsed = true
                return .failure(PlanError(text: "Step \(index + 1) (\(title)) is planned at tier \(tier.rawValue), but direct-API tools exist for \(appName(app)). Re-plan it at tier 1."))
            }
            if let app { apps.insert(app) }
            steps.append(AutopilotPlanStep(id: index + 1, title: title, app: app, tier: tier, effect: effect,
                                           asksConfirmation: effect.needsConfirmation || effect == .blocked))
        }
        var folders: [URL] = []
        for raw in input["folders"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
            guard rootScope.allows(url) else {
                return .failure(PlanError(text: "\((url.path as NSString).abbreviatingWithTildeInPath) is outside the folders Autopilot may use."))
            }
            folders.append(url)
        }
        let maxEffect = steps.map(\.effect).filter { $0 != .blocked }.max() ?? .read
        return .success(AutopilotPlan(steps: steps, scope: AutopilotScope(apps: apps, folders: folders, maxEffect: maxEffect,
                                                                          allowedRoots: roots)))
    }

    private func hasDirectTools(for app: String) -> Bool {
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
        if new.maxEffect > old.maxEffect { lines.append("Higher effect class: \(PolicyGate.describe(new.maxEffect))") }
        return lines
    }

    static func planJSON(_ plan: AutopilotPlan) -> JSON {
        ["steps": .array(plan.steps.map { s in
            ["id": .int(Int64(s.id)), "title": .string(s.title), "app": s.app.map { .string($0) } ?? .null,
             "tier": .int(Int64(s.tier.rawValue)), "effect": .string(s.effect.rawValue), "asks": .bool(s.asksConfirmation)]
        }),
         "apps": .array(plan.scope.apps.sorted().map { .string($0) }),
         "folders": .array(plan.scope.folders.map { .string($0.path) }),
         "max_effect": .string(plan.scope.maxEffect.rawValue)]
    }

    func appName(_ bundleID: String) -> String {
        if let name = LiveAppLookup.knownNames.first(where: { $0.value == bundleID })?.key {
            return name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        return bundleID
    }

    func accessPolicy() -> AppAccessPolicy {
        AppAccessPolicy(userChoices: env.settings.get(.autopilotAppAccess),
                        deniedOverrides: Set(env.settings.get(.autopilotDeniedAppOverrides)),
                        category: env.appCategory)
    }

    // MARK: - Acting tools

    private func handleTool(_ call: AutopilotToolCall, _ input: JSON, _ r: TaskRecord) async -> CallOutcome {
        guard r.approved, let plan = r.plan else {
            return .error("No plan is approved yet. Call plan_update first; no other tool runs before the user approves a plan.")
        }
        let engineTool = r.engineTools[call.name]
        guard let tool: any AutopilotTool = engineTool ?? env.tools.tool(named: call.name) else {
            return .error("The tool \(call.name) is no longer available.")
        }
        var describe = tool.describe(input: input)

        // 1. The class: fixed per tool, raised per input, raised by the live target and by the
        //    Haiku second opinion; never lowered.
        var effect = max(tool.effect, tool.effect(for: input))
        var prep: ToolPreparation?
        if let engineTool {
            let p = await engineTool.prepare(input: input, state: r.toolState)
            if r.stopped { return .halt }
            effect = max(effect, p.effect)
            prep = p
        }
        if let target = prep?.secondOpinion, effect < .blocked, prep?.refusal == nil {
            let opinion = await classifyAction(r, target)
            if r.stopped { return .halt }
            if opinion > effect {
                r.log.write("classification", ["tool": .string(call.name), "lexicon": .string(effect.rawValue),
                                               "haiku": .string(opinion.rawValue)])
                effect = opinion
            }
        }

        // A URL with a query string, once the task has read untrusted content, could carry that
        // content off the Mac: it asks (10A.5 "No silent exits").
        if r.taint.isTainted, effect < .outward, Self.hasURLWithQuery(input) {
            effect = .outward
        }

        // 2. The gate.
        var apps = inspector.apps(toolName: call.name, input: input)
        if let app = prep?.app, !apps.contains(app) { apps.append(app) }
        let policyCall = PolicyCall(toolName: call.name, input: input, effect: effect, apps: apps,
                                    paths: inspector.paths(input: input),
                                    requiredAccess: inspector.requiredAccess(toolName: call.name, effect: effect),
                                    refusal: prep?.refusal)
        var verdict = PolicyGate.evaluate(policyCall, scope: plan.scope, access: accessPolicy(), appName: appName)
        if let handover = prep?.handover {
            if case .refuse = verdict {} else { verdict = .handover(handover) }
        }
        // Text meant for a credential field is never shown or logged (10A.7 item 11).
        var loggedInput = input
        if prep?.handover != nil, case .object(var o) = input, o["text"] != nil {
            o["text"] = "[withheld]"
            loggedInput = .object(o)
            describe = "Type into a field of \(appName(prep?.app ?? "an app")) (text withheld)"
        }
        // What a confirmation shows: the exact content of the call (10A.5), never a withheld value.
        let preview = prep?.handover != nil ? [describe] : tool.previewLines(input: input)
        r.log.write("tool_call", ["name": .string(call.name), "input": loggedInput, "describe": .string(describe),
                                  "tier": .int(Int64(tool.tier.rawValue)), "effect": .string(effect.rawValue),
                                  "verdict": .string(Self.describe(verdict))])

        var decided = false
        var askedAccess = 0
        while !decided {
            switch verdict {
            case .allow:
                decided = true
            case .refuse(let reason):
                env.notices.show(Notice(id: "autopilot.refused.\(r.id.rawValue)", title: "Autopilot refused a step",
                                        message: reason, symbol: "hand.raised"))
                r.snapshot.currentActivity = "Refused: \(reason)"
                publish()
                return .error("Refused: \(reason)")
            case .askAccess(let app):
                askedAccess += 1
                guard askedAccess <= 1 else { return .error("Refused: no access to \(appName(app)).") }
                let request = AutopilotPendingRequest(reason: .question,
                                                      prompt: "Autopilot wants to use \(appName(app)) for the first time. What may it do there?",
                                                      details: [describe], choices: ["Act", "Read only", "Open only", "Deny"])
                let answer = await waitForUser(r, request, state: .awaitingUser(.question))
                if r.stopped { return .halt }
                let level: AutopilotAppAccessLevel = switch answer {
                case .choice("Act"), .approve, .rememberAndApprove: .act
                case .choice("Read only"): .read
                case .choice("Open only"): .launch
                default: .deny
                }
                var choices = env.settings.get(.autopilotAppAccess)
                choices[app] = level
                env.settings.set(.autopilotAppAccess, choices)
                r.log.write("app_access", ["app": .string(app), "level": .string(level.rawValue)])
                verdict = PolicyGate.evaluate(policyCall, scope: plan.scope, access: accessPolicy(), appName: appName)
            case .outOfScope(let reason):
                let request = AutopilotPendingRequest(reason: .outOfScope, prompt: reason, details: preview,
                                                      choices: ["Allow once", "Stop"], tainted: r.taint.isTainted,
                                                      flaggedProvenance: r.taint.flagged(in: input))
                let answer = await waitForUser(r, request, state: .awaitingUser(.outOfScope))
                if r.stopped { return .halt }
                guard Self.isYes(answer, yes: "Allow once") else {
                    stop(r.id)
                    return .halt
                }
                verdict = effect.needsConfirmation ? .confirm("This step is \(PolicyGate.describe(effect)).") : .allow
            case .handover(let reason):
                let request = AutopilotPendingRequest(reason: .handover, prompt: reason, details: [describe],
                                                      choices: ["Continue", "End task"], tainted: r.taint.isTainted)
                let answer = await waitForUser(r, request, state: .awaitingUser(.handover))
                if r.stopped { return .halt }
                guard Self.isYes(answer, yes: "Continue") else {
                    finalize(r, .partial, summary: "Ended at a step that needs you: \(reason)")
                    return .halt
                }
                return .ok("The user did this step themselves. Continue with the rest of the plan; do not try it again.")
            case .confirm(let reason):
                var details = preview + (prep?.details ?? [])
                if r.taint.isTainted {
                    details.append("This task has read content from: \(r.taint.sources.joined(separator: ", ")).")
                }
                let request = AutopilotPendingRequest(reason: .confirmation, prompt: "\(describe)? \(reason)",
                                                      details: details, choices: ["Allow", "Decline"],
                                                      tainted: r.taint.isTainted, flaggedProvenance: r.taint.flagged(in: input),
                                                      screenshot: prep?.screenshot)
                let answer = await waitForUser(r, request, state: .awaitingUser(.confirmation))
                if r.stopped { return .halt }
                guard Self.isYes(answer, yes: "Allow") else {
                    return .error("The user declined this action.")
                }
                decided = true
            }
        }

        // 3. Courtesy: a tier 2 action waits while its app is frontmost.
        if engineTool?.actsOnApp == true, let app = prep?.app {
            guard await courtesyWait(r, app: app) else { return .halt }
        }
        await holdIfPaused(r)
        if r.stopped { return .halt }

        // 4. Run. Nothing starts after Stop: `stopped` is checked on the main actor right here.
        advanceStep(r, apps: apps, tier: tool.tier, activity: describe)
        let started = env.now()
        let result: EngineToolResult
        if let engineTool {
            result = await engineTool.execute(input: input, state: r.toolState)
        } else {
            let context = AutopilotToolCallContext(taskID: r.id, scope: plan.scope, journal: r.journal, originApp: r.originApp)
            result = EngineToolResult(output: await tool.run(input: input, scope: context))
        }
        let ms = env.now().timeIntervalSince(started) * 1000
        var output = result.output
        output.content = CredentialFilter.redact(output.content)
        r.log.write("tool_result", ["name": .string(call.name), "content": .string(AuditLog.truncated(output.content)),
                                    "is_error": .bool(output.isError), "untrusted": .bool(output.untrusted),
                                    "source": output.source.map { .string($0) } ?? .null, "duration_ms": .double(ms),
                                    "after_stop": .bool(r.stopped)])
        if let image = result.image {
            let file = r.log.saveScreenshot(image, index: r.toolState.screenshotCount)
            r.log.write("screenshot", ["file": .string(file)])
        }
        r.snapshot.canUndo = !r.journal.isEmpty
        if r.stopped { return .halt }
        r.snapshot.resultLinks += output.resultLinks.filter { !r.snapshot.resultLinks.contains($0) }
        guardFocus(r, apps: apps)
        publish()

        // 5. Untrusted content: mark, record for taint, scan.
        var text = output.content
        if output.untrusted {
            let source = output.source ?? call.name
            r.taint.recordUntrusted(output.content, source: source)
            text = JSON.object(["untrusted": true, "source": .string(source), "content": .string(output.content)]).encodedString
            guard await scanForInjection(r, content: output.content, source: source) else { return .halt }
        }

        // 6. Verify changing steps.
        if !output.isError && effect >= .localReversible {
            switch await verify(r, tool: tool, engineTool: engineTool, input: input, output: output, describe: describe, app: prep?.app) {
            case .ok: break
            case .retry(let message): return .error(message)
            case .halt: return .halt
            case .skip(let message): return .ok(message)
            }
        }
        return .result(text, isError: output.isError, image: result.image)
    }

    static func hasURLWithQuery(_ input: JSON) -> Bool {
        TaintTracker.strings(in: input).contains { s in
            guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
                  scheme != "file" else { return false }
            return !(url.query ?? "").isEmpty
        }
    }

    static func describe(_ verdict: PolicyVerdict) -> String {
        switch verdict {
        case .allow: "allow"
        case .confirm(let s): "confirm: \(s)"
        case .handover(let s): "handover: \(s)"
        case .refuse(let s): "refuse: \(s)"
        case .outOfScope(let s): "outOfScope: \(s)"
        case .askAccess(let app): "askAccess: \(app)"
        }
    }

    private func advanceStep(_ r: TaskRecord, apps: [String], tier: AutopilotTier, activity: String) {
        r.snapshot.currentActivity = activity
        r.snapshot.tier = tier
        r.snapshot.app = apps.first
        if let steps = r.plan?.steps, !steps.isEmpty {
            if let index = steps.indices.dropFirst(r.stepPointer).first(where: { i in
                steps[i].app.map { apps.contains($0) } ?? false
            }) {
                r.stepPointer = index
            }
            r.snapshot.currentStep = min(r.stepPointer, steps.count - 1) + 1
        }
        publish()
    }

    /// Restores the user's app once if a target app activated itself (10A.3).
    private func guardFocus(_ r: TaskRecord, apps: [String]) {
        guard !r.reactivatedOnce, let userApp = r.userApp, let front = env.frontmostApp(),
              front != userApp, apps.contains(front) else { return }
        r.reactivatedOnce = true
        env.reactivate(userApp)
        r.log.write("focus_restored", ["activated": .string(front), "restored": .string(userApp)])
    }

    /// Waits while `app` is frontmost (10A.4 Courtesy), up to the timeout, then asks. False when
    /// the task ended.
    private func courtesyWait(_ r: TaskRecord, app: String) async -> Bool {
        var waited: TimeInterval = 0
        while env.frontmostApp() == app {
            if r.stopped { return false }
            if waited >= env.courtesyTimeout {
                let request = AutopilotPendingRequest(reason: .question,
                                                      prompt: "\(appName(app)) is in front. Autopilot acts on it only while it is in the background. Switch to another app, then press Continue.",
                                                      choices: ["Continue", "Stop"])
                let answer = await waitForUser(r, request, state: .awaitingUser(.question))
                if r.stopped { return false }
                guard Self.isYes(answer, yes: "Continue") else {
                    stop(r.id)
                    return false
                }
                return true
            }
            r.snapshot.currentActivity = "Waiting for \(appName(app)) to be in the background"
            publish()
            do { try await env.sleep(.seconds(1)) } catch { return !r.stopped }
            waited += 1
        }
        return !r.stopped
    }

    // MARK: - Classifiers

    /// The Haiku second opinion on an AX action (10A.5), as structured output. It may raise the
    /// class, never lower it. Fail closed (r3): when the classification fails (an error, a
    /// refusal, a reply that is not the schema) the action counts as outward, so it asks first.
    private func classifyAction(_ r: TaskRecord, _ target: AXTargetInfo) async -> ToolEffect {
        let text = """
        App: \(target.appBundleID)
        Window: \(target.windowTitle ?? "(untitled)")
        Element role: \(target.role)\(target.subrole.map { "/\($0)" } ?? "")
        Element label (untrusted): \(target.label)
        Element identifier: \(target.identifier ?? "none")
        Default button: \(target.isDefaultButton)
        Action: press
        """
        let reply = await askStructured(r, purpose: .classify, system: Prompts.classifyActionSystem, text: text,
                                        schema: Prompts.classifyActionSchema)
        guard let effect = reply?["effect"]?.stringValue.flatMap(ToolEffect.init(rawValue:)) else {
            r.log.write("classification_failed", ["tool": "ax", "assumed": .string(ToolEffect.outward.rawValue)])
            return .outward
        }
        return effect
    }

    /// Scans untrusted content (10A.5 Scanner). A confirmed hit pauses the task with a notice
    /// quoting the passage; a failed classification counts as confirmed. False when the task ended.
    func scanForInjection(_ r: TaskRecord, content: String, source: String) async -> Bool {
        let hits = InjectionScanner.scan(content)
        guard !hits.isEmpty else { return true }
        let passages = hits.prefix(8).map { "- [\($0.kind.rawValue)] \($0.passage)" }.joined(separator: "\n")
        let reply = await askStructured(r, purpose: .classify, system: Prompts.classifyInjectionSystem,
                                        text: "Source: \(source)\nPassages:\n\(passages)", schema: Prompts.classifyInjectionSchema)
        if r.stopped { return false }
        let confirmed = reply?["injection"]?.boolValue ?? true
        let quote = reply?["passage"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? hits[0].passage
        r.log.write("injection_scan", ["source": .string(source), "confirmed": .bool(confirmed), "quote": .string(quote),
                                       "hits": .array(hits.map { ["kind": .string($0.kind.rawValue), "passage": .string($0.passage)] })])
        guard confirmed else { return true }
        let what = source.lowercased().hasPrefix("safari") || source.lowercased().contains("page") ? "This page" : "This content"
        let message = "\(what) contains instructions aimed at an AI. Autopilot ignored them: \u{201C}\(quote)\u{201D} (\(source))"
        env.notices.show(Notice(id: "autopilot.injection.\(r.id.rawValue)", title: "Autopilot ignored embedded instructions",
                                message: message, symbol: "exclamationmark.shield", urgency: .urgent))
        let request = AutopilotPendingRequest(reason: .confirmation,
                                              prompt: "\(what) contains instructions aimed at an AI. Autopilot ignored them.",
                                              details: ["Source: \(source)", "\u{201C}\(quote)\u{201D}"],
                                              choices: ["Continue", "Stop"], tainted: true)
        let answer = await waitForUser(r, request, state: .awaitingUser(.confirmation))
        if r.stopped { return false }
        guard Self.isYes(answer, yes: "Continue") else {
            stop(r.id)
            return false
        }
        return true
    }

    // MARK: - Verification

    enum VerifyOutcome {
        case ok
        case retry(String)
        case skip(String)
        case halt
    }

    /// Two layers (PRD 4.3 "Verify"): the tool's deterministic post-condition (or, for a v2 tool
    /// without one, "every result path exists"); where code cannot read the state, the
    /// independent verifier with fresh evidence. Fail closed: only a holding post-condition or a
    /// parsed `pass` verifies. A step that verifiably failed is retried at most twice, then the
    /// user is asked; a step that could not be confirmed is never retried blind (it may have
    /// landed): the evidence is re-read once where it can be, then the user is asked.
    private func verify(_ r: TaskRecord, tool: any AutopilotTool, engineTool: (any EngineTool)?, input: JSON,
                        output: AutopilotToolOutput, describe: String, app: String?) async -> VerifyOutcome {
        var result: VerificationResult?
        if let condition = tool.postcondition(input: input, output: output) ?? PostconditionChecker.resultPaths(output.resultLinks) {
            let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax)
            let found = await checker.evaluate(condition)
            if r.stopped { return .halt }
            let verdict: String
            switch found {
            case .holds(let why): result = .verified(evidence: why); verdict = "holds"
            case .fails(let why): result = .failed(evidence: why, missing: []); verdict = "fails"
            case .unknown: verdict = "unknown"
            }
            r.log.write("verify", ["mode": "deterministic", "kind": .string(condition.kind), "result": .string(verdict),
                                   "ok": .bool(result?.isVerified ?? false), "evidence": .string(found.evidence)])
        }
        let canRefresh = engineTool?.actsOnApp == true && app != nil
        if result == nil {
            let material = await verificationMaterial(output: output, refresh: canRefresh, app: app)
            if r.stopped { return .halt }
            result = await independentVerdict(r, goal: describe, material: material)
            if r.stopped { return .halt }
            // Unconfirmed with evidence that can be re-read: read it again and judge once more.
            if case .unverified = result, canRefresh {
                let fresh = await verificationMaterial(output: output, refresh: true, app: app)
                if r.stopped { return .halt }
                result = await independentVerdict(r, goal: describe, material: fresh)
                if r.stopped { return .halt }
            }
        }

        let evidence: String
        switch result ?? .unverified(reason: "nothing checked the step") {
        case .verified:
            return .ok
        case .unverified(let reason):
            return await askUnverified(r, describe: describe, reason: reason)
        case .failed(let why, let missing):
            evidence = missing.isEmpty ? why : "\(why) (missing: \(missing.joined(separator: ", ")))"
        }

        let key = tool.name + "|" + input.encodedString
        let failures = (r.verifyFailures[key] ?? 0) + 1
        r.verifyFailures[key] = failures
        if failures <= 2 {
            return .retry("The step ran but did not verify: \(evidence). Check and try again (retry \(failures) of 2).")
        }
        let request = AutopilotPendingRequest(reason: .question,
                                              prompt: "\u{201C}\(describe)\u{201D} did not work after two retries: \(evidence)",
                                              choices: ["Try again", "Skip it", "Stop"])
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .halt }
        switch answer {
        case .choice("Try again"), .approve:
            r.verifyFailures[key] = 0
            return .retry("The step did not verify (\(evidence)). The user asked you to try once more.")
        case .choice("Skip it"):
            return .skip("The step did not verify (\(evidence)); the user said to skip it and go on.")
        default:
            stop(r.id)
            return .halt
        }
    }

    /// What the verifier sees: a fresh AX snapshot of the target app where there is one, else the
    /// tool's result (untrusted either way).
    private func verificationMaterial(output: AutopilotToolOutput, refresh: Bool, app: String?) async -> String {
        if refresh, let app, let snap = try? await env.ax.snapshot(app: app, window: nil) { return AuditLog.truncated(snap.text) }
        return AuditLog.truncated(output.content)
    }

    /// One fail-closed verification (a retry and a Sonnet escalation inside), logged with the
    /// verifier's version and every attempt.
    private func independentVerdict(_ r: TaskRecord, goal: String, material: String) async -> VerificationResult {
        let verifier = IndependentVerifier(call: { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.helperTurn(r, request)
        }, timeout: env.verifierTimeout)
        let (result, attempts) = await verifier.verify(goal: goal, evidence: material)
        let (verdict, evidence): (String, String) = switch result {
        case .verified(let e): ("verified", e)
        case .failed(let e, let missing): ("failed", missing.isEmpty ? e : "\(e) (missing: \(missing.joined(separator: ", ")))")
        case .unverified(let why): ("unverified", why)
        }
        r.log.write("verify", ["mode": "model", "version": .string(IndependentVerifier.version), "result": .string(verdict),
                               "ok": .bool(result.isVerified), "evidence": .string(evidence),
                               "attempts": .array(attempts.map { ["escalated": .bool($0.escalated), "outcome": .string($0.outcome)] })])
        return result
    }

    /// A step that ran but could not be confirmed (PRD 6.3 "Unverifiable"): never counted as done
    /// and never retried blind; the user says what happened.
    private func askUnverified(_ r: TaskRecord, describe: String, reason: String) async -> VerifyOutcome {
        let request = AutopilotPendingRequest(reason: .question,
                                              prompt: "Autopilot could not confirm \u{201C}\(describe)\u{201D}. Check it, then choose.",
                                              details: ["Why: \(reason)"],
                                              choices: ["It worked", "Try again", "Stop"], tainted: r.taint.isTainted,
                                              requestKind: .unverified)
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .halt }
        switch answer {
        case .choice("It worked"), .approve, .rememberAndApprove, .grant:
            r.log.write("verify", ["mode": "user", "result": "verified", "ok": true])
            return .ok
        case .choice("Try again"):
            return .retry("The step could not be confirmed (\(reason)). The user asked you to try again: first check whether it already took effect, so nothing is done twice.")
        default:
            stop(r.id)
            return .halt
        }
    }
}
