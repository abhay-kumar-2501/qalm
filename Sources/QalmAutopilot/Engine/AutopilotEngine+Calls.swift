import Foundation
import QalmCore

/// Handling one tool call: control tools, the policy gate, confirmations, running, the
/// credential filter, taint, the injection scanner and verification.
extension AutopilotEngine {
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

    /// A call that passed the class, the gate, any confirmation and the courtesy wait, ready to run.
    struct ReadyCall {
        var call: AutopilotToolCall
        var input: JSON
        var tool: any AutopilotTool
        var engineTool: (any EngineTool)?
        var effect: ToolEffect
        var describe: String
        var apps: [String]
        var prep: ToolPreparation?
        var scope: AutopilotScope
        /// Dry run (PRD 8.10): simulate against the overlay instead of running.
        var simulate = false
        /// The report note for this call (would ask, under a grant).
        var note: String?
        /// `dryRun(input:)`, taken before the call runs (PRD 8.10 report).
        var effectText = ""
        /// The class the gate judged; a call whose class changed by execution (a file that
        /// appeared after a "Create" card) does not run.
        var actionClass: ActionClass?
    }

    enum Prepared {
        case done(CallOutcome)
        case ready(ReadyCall)
    }

    /// One acting call, start to finish: prepare (class, gate, confirmation), run (with the
    /// transient retry of PRD 6.3), then complete (filter, taint, scan, deterministic check).
    func handleTool(_ call: AutopilotToolCall, _ input: JSON, _ convo: StepConversation, _ r: TaskRecord) async -> CallOutcome {
        switch await prepareCall(call, input, r) {
        case .done(let outcome):
            return outcome
        case .ready(let ready):
            // PRD 4.9: the write-ahead record of the changing call in flight.
            let changing = ready.effect >= .localReversible
            var leased: Set<ResourceKey>
            switch await takeCallLeases(r, ready) {
            case .halt: return .halt
            case .notRun(let text): return .error(text)
            case .held(let keys): leased = keys
            }
            if changing, !ready.simulate { writeIntent(r, convo, ready) }
            let started = env.now()
            var result = await executeCall(ready, r)
            var attempt = 0
            var notRun: String?  // the retry could not retake its leases: the last attempt ran, its result stands
            while result.output.isError, !r.stopped, attempt < FailureClassifier.backoff.count,
                  FailureClassifier.classify(toolError: result.output.content) == .transient,
                  FailureClassifier.mayRetry(ready.tool, effect: ready.effect) {
                r.log.write("retry", ["class": .string(FailureClass.transient.rawValue), "tool": .string(call.name),
                                      "error": .string(AuditLog.truncated(result.output.content)), "attempt": .int(Int64(attempt + 1))])
                releaseLeases(r, keys: leased)  // call leases are not held through the back-off
                do { try await env.sleep(FailureClassifier.backoff[attempt]) } catch { return .halt }
                if r.stopped { return .halt }
                switch await takeCallLeases(r, ready) {
                case .halt: return .halt
                case .notRun(let text): (notRun, leased, attempt) = (text, [], FailureClassifier.backoff.count); continue
                case .held(let keys): leased = keys
                }
                attempt += 1
                result = await executeCall(ready, r)
            }
            releaseLeases(r, keys: leased)
            let outcome = await completeCall(ready, result, ms: env.now().timeIntervalSince(started) * 1000, convo, r)
            // Cleared once its post-condition was checked; a halt (Stop, quit) leaves it for resume.
            if changing, case .result = outcome { clearIntent(r) }
            if let notRun, case .result(let text, _, let image) = outcome { return .result(text + "\n(Retry) " + notRun, isError: true, image: image) }
            return outcome
        }
    }

    func prepareCall(_ call: AutopilotToolCall, _ input: JSON, _ r: TaskRecord) async -> Prepared {
        r.handedBack = false
        guard r.approved, let plan = r.plan else {
            return .done(.error("No plan is approved yet; no tool runs before the user approves a plan."))
        }
        let engineTool = r.engineTools[call.name]
        guard let tool: any AutopilotTool = engineTool ?? env.tools.tool(named: call.name) else {
            return .done(.error("The tool \(call.name) is no longer available."))
        }
        var describe = tool.describe(input: input)

        // 1. The class: fixed per tool, raised per input, raised by the live target and by the
        //    Haiku second opinion; never lowered.
        var effect = max(tool.effect, tool.effect(for: input))
        var prep: ToolPreparation?
        if let engineTool {
            let p = await engineTool.prepare(input: input, state: r.toolState)
            if r.stopped { return .done(.halt) }
            effect = max(effect, p.effect)
            prep = p
        }
        if let target = prep?.secondOpinion, effect < .blocked, prep?.refusal == nil {
            let opinion = await classifyAction(r, target)
            if r.stopped { return .done(.halt) }
            if opinion > effect {
                r.log.write("classification", ["tool": .string(call.name), "lexicon": .string(effect.rawValue),
                                               "haiku": .string(opinion.rawValue)])
                effect = opinion
            }
        }

        // §6.7: once the task holds private data or untrusted content, some steps always ask, with
        // a plain reason, and no grant covers them (10A.5 "No silent exits"):
        // - a call that opens or fetches a risky URL (or an outward call carrying one), which could
        //   carry that data off the Mac; a link inside a note or file body opens nothing;
        // - a file write that replaces a file or carries text the task read;
        // - opening a file the task made or changed, or opening one with an app it picked.
        var urlRisks: [String] = []
        var askReasons: [String] = []
        if r.taint.isTainted || r.taint.hasReadPrivateData {
            let read = r.taint.sources.isEmpty ? "your files" : r.taint.sources.joined(separator: ", ")
            if Self.opensURLs(call.name) || effect >= .outward {
                // Only pinned sites: the planner's draft sites are unvetted.
                let sites = (plan.commitments?.sites ?? []).union(plan.scope.commitments?.sites ?? [])
                // A document's file path is not an address; any URL in its other arguments still is.
                var scanned = input
                if call.name == "documents_open", case .object(var o) = input, o["path"]?.stringValue?.contains("://") == false {
                    o["path"] = nil
                    scanned = .object(o)
                }
                urlRisks = URLRisk.risks(in: scanned, taint: r.taint, sites: Set(sites.map(Domains.registrable)))
                if !urlRisks.isEmpty { askReasons.append("This task holds data it read, and this address could carry it off your Mac.") }
            }
            if call.name == "files_write_text" {
                let path = (input["path"]?.stringValue).map { ($0 as NSString).expandingTildeInPath }
                let content = String((input["content"]?.stringValue ?? "").lowercased().filter { $0.isLetter || $0.isNumber })
                if let source = r.taint.untrustedValueHit(in: content, runs: false) {
                    askReasons.append("This would write text from \(source) into a file.")
                } else if r.taint.isTainted, // files the user named are private, not taint (`isUsersOwnRead`)
                          tool.actionClass(for: input) == .writeOverwrite || path.map(FileManager.default.fileExists(atPath:)) == true {
                    askReasons.append("This would change an existing file after reading \(read).")
                }
            }
            if call.name == "documents_open" {
                if let raw = input["path"]?.stringValue, Self.touchedThisTask(raw, journal: r.journal.entries) {
                    askReasons.append("This file was made or changed during this task, after it read \(read).")
                }
                if let app = input["app"]?.stringValue, !app.isEmpty {
                    askReasons.append("This would open the file with \(appName(app)), chosen after reading \(read).")
                }
            }
            if !askReasons.isEmpty, effect < .outward { effect = .outward }
        }
        let alwaysAsks = !askReasons.isEmpty

        // 2. The action class (PRD 8.2): the tool's own for this input, raised with the effect.
        let declared = engineTool != nil && effect > .read
            ? (prep?.actionClass.flatMap { effect == .localReversible ? $0 : nil } ?? ActionClassifier.axClass(for: effect))
            : tool.actionClass(for: input)
        let actionClass = ActionClassifier.classify(declared: declared, effect: effect, input: input,
                                                    blockedReason: prep?.handover ?? prep?.refusal)
        let overlay = dryRunOverlay(r)
        let simulate = overlay != nil && effect >= .localReversible
        // A dry run reports what the gate would do at the level a real run would use.
        let level = overlay != nil ? reportingLevel(r) : autonomy(r)

        // 3. The gate (v3): the v2 table, the autonomy level, then grants at level 3.
        var apps = inspector.apps(toolName: call.name, input: input)
        if let app = prep?.app, !apps.contains(app) { apps.append(app) }
        let paths = inspector.paths(input: input)
        let policyCall = PolicyCall(toolName: call.name, input: input, effect: effect, apps: apps, paths: paths,
                                    requiredAccess: inspector.requiredAccess(toolName: call.name, effect: effect),
                                    refusal: prep?.refusal, actionClass: actionClass)
        let grantRequest = grantRequest(actionClass, toolName: call.name, input: input, apps: apps, paths: paths)
        // Taint labels on every argument and the rule of two (PRD 8.5).
        if !grantRequest.recipients.isEmpty { await refreshContacts(r, addresses: grantRequest.recipients) }
        let labels = argumentLabels(r, input: input, engineTool: engineTool != nil, effect: effect)
        let rule = RuleOfTwo.evaluate(effect: effect, labels: labels, taskReadPrivateData: r.taint.hasReadPrivateData,
                                      shipsFiles: !grantRequest.attachments.isEmpty)
        func decide() -> PolicyDecision {
            PolicyGate.decide(policyCall, scope: plan.scope, access: accessPolicy(), autonomy: level, request: grantRequest,
                              grants: env.grants.grants, context: grantContext(r, input: input, rule: rule), ruleOfTwo: rule,
                              appName: appName)
        }
        /// A step that always asks (above): a confirmation, never a grant.
        func askIfAlways(_ decision: inout PolicyDecision, _ verdict: inout PolicyVerdict) {
            guard alwaysAsks else { return }
            let why = askReasons.joined(separator: " ")
            switch verdict {
            case .allow: verdict = .confirm(why)
            case .confirm(let reason): verdict = .confirm("\(reason) \(why)")
            default: break
            }
            if decision.grant != nil { decision.grantSkipped.append("this step always asks") }
            decision.grant = nil
        }
        var decision = decide()
        var verdict = decision.verdict
        if let handover = prep?.handover {
            if case .refuse = verdict {} else { verdict = .handover(handover) }
            decision.grant = nil
        }
        // A prompt hosted by macOS itself is the user's to answer (PRD 8.6).
        if effect > .read, let host = apps.first(where: { Self.systemPromptHosts.contains($0) }) {
            verdict = .handover(HandoffKind.systemDialog.prompt(target: appName(host)))
            decision.grant = nil
        }
        askIfAlways(&decision, &verdict)
        // Plan pinning (PRD 8.4): an outward call past the commitments is a widening. It asks
        // with where each new value came from, and no grant covers it.
        var widenings: [Commitments.Widening] = []
        if let pinned = plan.commitments, effect == .outward {
            switch verdict {
            case .allow, .confirm:
                widenings = Commitments.check(grantRequest, effect: effect, pinned: pinned, outwardSoFar: r.outwardCount,
                                              trust: trust(r), provenance: { self.provenance(r, $0) })
                if !widenings.isEmpty { decision.grant = nil }
            default:
                break
            }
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
                                  "action_class": .string(actionClass.rawValue), "autonomy": .int(Int64(level.rawValue)),
                                  "verdict": .string(Self.describe(verdict)),
                                  "grant": decision.grant.map { .string($0.id) } ?? .null,
                                  "grant_skipped": .array(decision.grantSkipped.map { .string($0) }),
                                  "labels": Self.labelsJSON(labels),
                                  "rule_of_two": ["untrusted": .bool(rule.untrustedInfluence), "private": .bool(rule.privateData),
                                                  "changing": .bool(rule.changing), "holds": .bool(rule.holds)],
                                  "widening": .array(widenings.map { .string($0.text) }),
                                  "dry_run": .bool(simulate)])

        // Dry run: a changing call is simulated; the report says what the gate would have done.
        if simulate {
            if case .refuse(let reason) = verdict {
                return .done(.error("Refused: \(reason)"))
            }
            let note = widenings.isEmpty ? dryRunNote(verdict, grant: decision.grant)
                : "would ask you first: \(widenings.map(\.text).joined(separator: "; "))"
            // Count it, so a later outward call past the plan's limit shows as a widening too.
            if effect == .outward { r.outwardCount += 1 }
            return .ready(ReadyCall(call: call, input: input, tool: tool, engineTool: engineTool, effect: effect,
                                    describe: describe, apps: apps, prep: prep, scope: plan.scope, simulate: true, note: note,
                                    effectText: tool.dryRun(input: input)))
        }
        if let grant = decision.grant {
            useGrant(r, grant, request: grantRequest, toolName: call.name, describe: describe)
        }

        if !widenings.isEmpty {
            // One card: what is new, where it came from, and the exact payload (PRD 8.4).
            let tainted = widenings.contains(where: \.tainted)
            var details = widenings.map(\.text)
            details.append("Exactly what would run:")
            details += preview + urlRisks.map { "Full address: \($0)" }
            if r.taint.isTainted { details.append("This task has read content from: \(r.taint.sources.joined(separator: ", ")).") }
            details.append("No grant covers a change of plan.")
            let request = AutopilotPendingRequest(reason: .outOfScope,
                                                  prompt: "\(describe)? This goes beyond the plan you approved.",
                                                  details: details, choices: ["Allow once", "Decline"],
                                                  tainted: tainted || r.taint.isTainted,
                                                  flaggedProvenance: widenings.filter(\.tainted).map(\.text),
                                                  actionClass: actionClass, taint: Set(labels.values.flatMap { $0 }),
                                                  requestKind: .widening)
            let answer = await waitForUser(r, request, state: .awaitingUser(.outOfScope))
            if r.stopped { return .done(.halt) }
            guard Self.isYes(answer, yes: "Allow once") else {
                r.log.write("widening_declined", ["tool": .string(call.name)])
                return .done(.error("The user declined: this goes beyond the approved plan. Do not try it again; continue within the plan."))
            }
            r.log.write("widening_allowed", ["tool": .string(call.name), "lines": .array(widenings.map { .string($0.text) })])
            if effect.needsConfirmation { r.receiptOutward.append("Confirmed by you: \(describe)") }
            prep?.confirmedByUser = true
            verdict = .allow
        }

        var decided = false
        var askedAccess = 0
        while !decided {
            switch verdict {
            case .allow:
                decided = true
            case .refuse(let reason):
                env.notices.show(Notice(id: "autopilot.refused.\(r.id.rawValue)", title: "A background task refused a step",
                                        message: reason, symbol: "hand.raised"))
                r.snapshot.currentActivity = "Refused: \(reason)"
                publish()
                return .done(.error("Refused: \(reason)"))
            case .askAccess(let app):
                askedAccess += 1
                guard askedAccess <= 1 else { return .done(.error("Refused: no access to \(appName(app)).")) }
                let request = AutopilotPendingRequest(reason: .question,
                                                      prompt: "A background task wants to use \(appName(app)) for the first time. What may it do there?",
                                                      details: [describe], choices: ["Act", "Read only", "Open only", "Deny"])
                let answer = await waitForUser(r, request, state: .awaitingUser(.question))
                if r.stopped { return .done(.halt) }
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
                decision = decide()
                verdict = decision.verdict
                askIfAlways(&decision, &verdict)
                if let grant = decision.grant {
                    useGrant(r, grant, request: grantRequest, toolName: call.name, describe: describe)
                }
            case .outOfScope(let reason):
                let request = AutopilotPendingRequest(reason: .outOfScope, prompt: reason,
                                                      details: preview + urlRisks.map { "Full address: \($0)" },
                                                      choices: ["Allow once", "Decline", "Stop"], tainted: r.taint.isTainted,
                                                      flaggedProvenance: r.taint.flagged(in: input), actionClass: actionClass,
                                                      taint: Set(labels.values.flatMap { $0 }))
                let answer = await waitForUser(r, request, state: .awaitingUser(.outOfScope))
                if r.stopped { return .done(.halt) }
                if answer == .choice("Decline") {
                    r.log.write("widening_declined", ["tool": .string(call.name)])
                    return .done(.error("The user declined: this is outside the approved plan. Do not try it again; continue within the plan."))
                }
                guard Self.isYes(answer, yes: "Allow once") else {
                    stop(r.id)
                    return .done(.halt)
                }
                // No grant covers a widening (PRD 8.4): it confirms as the level says.
                let asks = effect.needsConfirmation || (level == .confirmEach && effect >= .localReversible)
                verdict = asks ? .confirm("This step is \(PolicyGate.describe(effect)).") : .allow
            case .handover(let reason):
                let kind = HandoffDetector.kind(for: reason + " " + describe, app: apps.first)
                return .done(await handOff(r, kind: kind, target: apps.first.map(appName), reason: nil, details: [describe],
                                           actionClass: actionClass, prompt: reason))
            case .confirm(let reason):
                var details = preview + (prep?.details ?? []) + urlRisks.map { "Full address: \($0)" }
                if r.taint.isTainted {
                    details.append("This task has read content from: \(r.taint.sources.joined(separator: ", ")).")
                }
                if !decision.grantSkipped.isEmpty {
                    details.append("Your grant was not used: \(decision.grantSkipped.joined(separator: "; ")).")
                }
                if rule.untrustedInfluence {
                    details.append("Shaped by content from: \(rule.untrustedSources.joined(separator: ", ")).")
                }
                // "Always allow…" offers the narrowest grant that would have covered this call.
                let suggested = alwaysAsks ? nil : GrantSuggester.narrowest(grantRequest, origin: "Confirmation card: \(describe)", now: env.now())
                let request = AutopilotPendingRequest(reason: .confirmation, prompt: "\(describe)? \(reason)",
                                                      details: details, choices: ["Allow", "Decline"],
                                                      tainted: r.taint.isTainted, flaggedProvenance: r.taint.flagged(in: input),
                                                      screenshot: prep?.screenshot, actionClass: actionClass,
                                                      suggestedGrant: suggested, taint: Set(labels.values.flatMap { $0 }))
                let answer = await waitForUser(r, request, state: .awaitingUser(.confirmation))
                if r.stopped { return .done(.halt) }
                guard Self.isYes(answer, yes: "Allow") else {
                    return .done(.error("The user declined this action."))
                }
                if case .grant(let grant) = answer, !alwaysAsks {
                    _ = acceptGrant(r, grant, expected: actionClass, describe: describe)
                }
                if effect.needsConfirmation {
                    r.receiptOutward.append("Confirmed by you: \(describe)")
                }
                // The confirmed action stays bound to the control shown (`ToolPreparation.binding`).
                prep?.confirmedByUser = true
                decided = true
            }
        }

        // 4. Rate limits (PRD 8.2), whatever approved the call.
        let fileOps = Self.fileOperations(toolName: call.name, effect: effect, paths: paths)
        guard await enforceRateLimits(r, effect: effect, fileOps: fileOps, describe: describe) else {
            return .done(r.stopped ? .halt : .error("The user declined this action (over a rate limit)."))
        }

        // 5. Courtesy: a tier 2 action waits while its app is frontmost.
        if engineTool?.actsOnApp == true, let app = prep?.app {
            guard await courtesyWait(r, app: app) else { return .done(.halt) }
        }
        if await holdIfPaused(r) || r.handedBack {
            r.handedBack = false
            return .done(r.stopped ? .halt : .error(handBackNotRun(r)))
        }
        if r.stopped { return .done(.halt) }

        let note: String? = decision.grant.map { "under your grant \u{2018}\($0.summary(appName: appName))\u{2019}" }
            ?? (prep?.confirmedByUser == true ? "asked you first" : nil)
        return .ready(ReadyCall(call: call, input: input, tool: tool, engineTool: engineTool, effect: effect,
                                describe: describe, apps: apps, prep: prep, scope: plan.scope, note: note,
                                effectText: tool.dryRun(input: input), actionClass: engineTool == nil ? tool.actionClass(for: input) : nil))
    }

    /// Engine tools settle their class from the live target, not from `actionClass(for:)`.
    func engineToolClassStable(_ ready: ReadyCall) -> Bool { ready.engineTool == nil }

    static func labelsJSON(_ labels: [String: Set<TaintLabel>]) -> JSON {
        .object(labels.mapValues { set in
            .array(set.map { label in label.source.map { "\(label.kind.rawValue):\($0)" } ?? label.kind.rawValue }.sorted().map { .string($0) })
        })
    }

    /// Runs a prepared call. Nothing starts after Stop: `stopped` is checked on the main actor
    /// right before.
    func executeCall(_ ready: ReadyCall, _ r: TaskRecord) async -> EngineToolResult {
        guard !r.stopped else { return EngineToolResult(output: .error("Stopped.")) }
        advanceStep(r, apps: ready.apps, tier: ready.tool.tier, activity: ready.describe)
        if ready.simulate, let overlay = r.overlay {
            return EngineToolResult(output: overlay.simulate(tool: ready.call.name, input: ready.input, describe: ready.effectText))
        }
        if let engineTool = ready.engineTool {
            return await engineTool.execute(input: ready.input, prep: ready.prep, state: r.toolState)
        }
        // The class must still be the one the user (or the gate) approved.
        if let approved = ready.actionClass, engineToolClassStable(ready), let now = ready.tool.actionClass(for: ready.input),
           now != approved {
            return EngineToolResult(output: .error("Not run: \(ready.describe) changed since it was approved (now \(now.rawValue), was \(approved.rawValue)); for example the file appeared meanwhile. Nothing was changed. Call it again to be asked anew."))
        }
        let context = AutopilotToolCallContext(taskID: r.id, scope: ready.scope, journal: r.journal, originApp: r.originApp,
                                               isDryRun: r.overlay != nil, taskFolder: r.log.directory)
        var output = await ready.tool.run(input: ready.input, scope: context)
        if let overlay = r.overlay { output = overlay.adjust(tool: ready.call.name, input: ready.input, output: output) }
        return EngineToolResult(output: output)
    }

    /// After the run: the credential filter, the log, untrusted content, the deterministic
    /// post-condition of a changing call, grounding and hand-off signals, and the detectors.
    func completeCall(_ ready: ReadyCall, _ result: EngineToolResult, ms: Double, _ convo: StepConversation,
                      _ r: TaskRecord) async -> CallOutcome {
        let call = ready.call
        let effect = ready.effect
        var output = result.output
        output.content = CredentialFilter.redact(output.content)
        r.log.write("tool_result", ["name": .string(call.name), "content": .string(AuditLog.truncated(output.content)),
                                    "is_error": .bool(output.isError), "untrusted": .bool(output.untrusted),
                                    "source": output.source.map { .string($0) } ?? .null, "duration_ms": .double(ms),
                                    "after_stop": .bool(r.stopped), "step": .int(Int64(convo.stepID))])
        if let image = result.image {
            let file = r.log.saveScreenshot(image, index: r.toolState.screenshotCount)
            r.log.write("screenshot", file.map { ["file": JSON.string($0)] } ?? ["file": .null, "screenshot": "notSaved"])
        }
        r.snapshot.canUndo = !r.journal.isEmpty
        if r.stopped { return .halt }
        r.snapshot.resultLinks += output.resultLinks.filter { !r.snapshot.resultLinks.contains($0) }
        guardFocus(r, apps: ready.apps)
        publish()

        // Untrusted content: mark, record for taint, scan, and long text through the quarantined
        // reader (PRD 8.5), so the actor sees typed, labelled values instead of raw text.
        var text = output.content
        if output.untrusted {
            let source = output.source ?? call.name
            // A file the user named is their private data, not untrusted content (it never taints).
            let ownFile = isUsersOwnRead(call.name, ready.input, r)
            if ownFile { r.taint.recordPrivate(output.content, source: source) }
            else { r.taint.recordUntrusted(output.content, source: source) }
            checkpoint(r)                        // per-value taint is never lost to a crash
            text = JSON.object(["untrusted": true, "source": .string(source), "content": .string(output.content)]).encodedString
            let confirmedBefore = r.injectionConfirmed
            guard await scanForInjection(r, content: output.content, source: source) else { return .halt }
            if !ownFile, !output.isError, let read = await quarantine(r, toolName: call.name, content: output.content, source: source,
                                                            produces: r.planned[convo.index].produces) {
                if r.stopped { return .halt }
                checkpoint(r)
                text = JSON.object(["untrusted": true, "source": .string(source), "content": read]).encodedString
                // The scanner stays an extra layer on the reader's structured output.
                if !(r.injectionConfirmed && !confirmedBefore) {
                    guard await scanForInjection(r, content: QuarantinedReader.values(read).joined(separator: "\n"),
                                                 source: "reader: \(source)") else { return .halt }
                }
            }
        }

        let changing = effect >= .localReversible
        if changing, !output.isError {
            let effectRecord = DryRunOverlay.Effect(tool: call.name, text: ready.effectText, note: ready.note)
            if ready.simulate { r.overlay?.record(effectRecord) } else { r.effects.append(effectRecord) }
            r.log.write("effect", ["tool": .string(call.name), "text": .string(effectRecord.text),
                                   "note": effectRecord.note.map { .string($0) } ?? .null, "simulated": .bool(ready.simulate)])
        }
        if changing, ready.simulate {
            convo.changingCalls += 1
            convo.material.append("\(ready.describe): simulated (preview only)")
            return .result(text, isError: output.isError, image: result.image)
        }
        switch convo.detector.record(tool: call.name, input: ready.input, changing: changing && !output.isError,
                                     output: changing ? nil : output.content) {
        case .none: break
        case .note(let note):
            r.log.write("stall_note", ["step": .int(Int64(convo.stepID)), "tool": .string(call.name)])
            convo.pendingNote = note
        case .stall(let stall):
            if convo.pendingFailure == nil {
                convo.pendingFailure = FailureRecord(failureClass: .stall, step: convo.stepID,
                                                     stepTitle: r.planned[convo.index].step.title,
                                                     detail: "The step was stopped because \(stall.reason).")
                r.log.write("stall", ["step": .int(Int64(convo.stepID)), "kind": .string(stall.rawValue)])
            }
        }

        if output.isError {
            switch FailureClassifier.classify(toolError: output.content) {
            case .groundingMiss?:
                convo.groundingMisses += 1
                r.log.write("recovery", ["class": "groundingMiss", "step": .int(Int64(convo.stepID)), "count": .int(Int64(convo.groundingMisses))])
                if convo.groundingMisses >= 2 {
                    if convo.pendingFailure == nil {
                        convo.pendingFailure = FailureRecord(failureClass: .groundingMiss, step: convo.stepID,
                                                             stepTitle: r.planned[convo.index].step.title,
                                                             detail: "The target could not be found twice: \(AuditLog.truncated(output.content, limit: 200))",
                                                             switchSurface: true)
                    }
                } else {
                    convo.pendingNote = "Operator note: the element was not found. Re-observe first (take a fresh ax_snapshot or window_screenshot) and act on what it shows now."
                }
            case .environmentBlock?:
                return await handOff(r, kind: HandoffDetector.kind(for: output.content, app: ready.apps.first),
                                     target: ready.apps.first.map(appName), reason: nil, details: [ready.describe],
                                     prompt: "This needs you: \(AuditLog.truncated(output.content, limit: 200))")
            default:
                break
            }
            return .result(text, isError: true, image: result.image)
        }

        // A changing call: its deterministic post-condition, where the tool or its result paths
        // give one (PRD 4.3 "Verify" layer 1). The step's own check comes at step_done.
        if changing {
            convo.changingCalls += 1
            convo.material.append("\(ready.describe): \(AuditLog.truncated(output.content, limit: 600))")
            if let condition = ready.tool.postcondition(input: ready.input, output: output) ?? PostconditionChecker.resultPaths(output.resultLinks) {
                let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax, blackboard: r.blackboard.plain)
                let found = await checker.evaluate(condition)
                if r.stopped { return .halt }
                let verdict = switch found { case .holds: "holds"; case .fails: "fails"; case .unknown: "unknown" }
                r.log.write("verify", ["mode": "deterministic", "kind": .string(condition.kind), "result": .string(verdict),
                                       "ok": .bool(verdict == "holds"), "evidence": .string(found.evidence),
                                       "step": .int(Int64(convo.stepID))])
                switch found {
                case .holds:
                    r.heldConditions[convo.stepID, default: []].append(condition)
                case .fails(let why):
                    return await wrongEffect(r, convo, evidence: why)
                case .unknown:
                    convo.uncheckedChanges += 1
                }
            } else {
                convo.uncheckedChanges += 1
            }
        }
        return .result(text, isError: false, image: result.image)
    }

    /// PRD 6.3 "Wrong effect": undo the step's journaled effects, then one retry on another route;
    /// a second wrong effect returns the step to the planner.
    func wrongEffect(_ r: TaskRecord, _ convo: StepConversation, evidence: String) async -> CallOutcome {
        convo.wrongEffects += 1
        let undone = await undoStep(r, convo)
        // The step starts again from its original state: what it did so far no longer counts.
        convo.changingCalls = 0
        convo.uncheckedChanges = 0
        convo.material = []
        r.heldConditions[convo.stepID] = nil
        r.log.write("recovery", ["class": "wrongEffect", "step": .int(Int64(convo.stepID)), "count": .int(Int64(convo.wrongEffects)),
                                 "evidence": .string(evidence), "undone": .int(Int64(undone))])
        let undoneText = undone > 0 ? " Its changes in this step were undone, so start again from the original state." : ""
        if convo.wrongEffects >= 2 {
            if convo.pendingFailure == nil {
                convo.pendingFailure = FailureRecord(failureClass: .wrongEffect, step: convo.stepID,
                                                     stepTitle: r.planned[convo.index].step.title,
                                                     detail: "It ran twice but did not verify: \(evidence)")
            }
            return .error("The step did not verify again: \(evidence).\(undoneText) The step goes back to the planner.")
        }
        return .error("The step ran but did not verify: \(evidence).\(undoneText) Try a different route.")
    }

    /// Undoes the journal entries this step wrote, newest first. Returns how many were undone.
    func undoStep(_ r: TaskRecord, _ convo: StepConversation) async -> Int {
        let results = await r.journal.undo(since: convo.journalStart, using: env.undoPerformer)
        r.snapshot.canUndo = !r.journal.isEmpty
        if !results.isEmpty { r.log.write("step_undo", ["step": .int(Int64(convo.stepID)), "results": .array(results.map { .string($0.text) })]) }
        return results.filter { if case .undone = $0 { true } else { false } }.count
    }

    /// True when a read is of the user's own data: `files_read_text` of a file the user named (or
    /// one in a folder they named), inside the scope. Untrusted whatever the user said: anything in
    /// Downloads (resolved, any case), a file with a quarantine or "where from" mark (downloads,
    /// mail attachments), one inside a git working copy (someone else's text), and every folder
    /// listing (file names can be chosen by whoever sent the file). Files from mail or the web,
    /// and files found by searching elsewhere, stay untrusted too.
    func isUsersOwnRead(_ toolName: String, _ input: JSON, _ r: TaskRecord) -> Bool {
        guard toolName == "files_read_text", let raw = input["path"]?.stringValue, let scope = r.plan?.scope else { return false }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        guard scope.allows(url) else { return false }
        if Self.isInDownloads(url) { return false }
        for mark in ["com.apple.quarantine", "com.apple.metadata:kMDItemWhereFroms"]
        where getxattr(url.path, mark, nil, 0, 0, 0) >= 0 { return false }
        let roots = scope.allowedRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() }
        var folder = url.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<32 {                                  // up to the scope root, bounded
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return false }
            let path = folder.path.lowercased()
            if roots.contains(path) || path == "/" { break }
            folder.deleteLastPathComponent()
        }
        return r.taint.isUserNamedPath(url, roots: scope.allowedRoots)
    }

    /// True when `url` (symlinks resolved, any case) is the Downloads folder or inside it.
    static func isInDownloads(_ url: URL,
                              downloads: [URL] = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)) -> Bool {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        return downloads.contains { folder in
            let d = folder.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            return resolved == d || resolved.hasPrefix(d + "/")
        }
    }

    /// Tools that open or fetch what a URL names.
    static func opensURLs(_ toolName: String) -> Bool {
        toolName == "urls_open" || toolName == "documents_open" || toolName.hasPrefix("safari_")
    }

    /// True when `path` is (or is inside) a file this task created, downloaded, changed, moved or
    /// renamed, by its undo journal.
    static func touchedThisTask(_ path: String, journal: [UndoEntry]) -> Bool {
        func norm(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let p = norm(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        return journal.contains { entry in
            let touched: URL? = switch entry {
            case .created(let u), .downloaded(let u), .modifiedFile(let u, _), .moved(_, let u), .renamed(_, let u): u
            default: nil
            }
            guard let t = touched.map(norm) else { return false }
            return p == t || p.hasPrefix(t + "/")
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

    func advanceStep(_ r: TaskRecord, apps: [String], tier: AutopilotTier, activity: String) {
        r.snapshot.currentActivity = activity
        r.snapshot.tier = tier
        r.snapshot.surface = tier.surface
        r.snapshot.app = apps.first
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
        let held = env.frontmostApp() == app
        if held { r.snapshot.holdDetail = appName(app); setState(r, .waiting(.courtesy)) }
        defer { if held, !r.stopped, case .waiting = r.state { r.snapshot.holdDetail = nil; setActive(r) } }
        while env.frontmostApp() == app {
            if r.stopped { return false }
            if waited >= env.courtesyTimeout {
                let request = AutopilotPendingRequest(reason: .question,
                                                      prompt: "\(appName(app)) is in front. A background task acts on it only while it is in the background. Switch to another app, then press Continue.",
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
        // Scan the text as it reads, not its JSON encoding: an escaped line break ("\\n") would
        // glue a line's first word to the one before and hide it from the word-boundary rules.
        let readable = (try? JSON.parse(content)).map { TaintTracker.strings(in: $0).joined(separator: "\n") } ?? content
        let hits = InjectionScanner.scan(readable.isEmpty ? content : readable)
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
        // A confirmed hit disables grants for the rest of the task (PRD 8.5).
        r.injectionConfirmed = true
        checkpoint(r)
        let what = source.lowercased().hasPrefix("safari") || source.lowercased().contains("page") ? "This page" : "This content"
        let message = "\(what) contains instructions aimed at an AI. A background task ignored them: \u{201C}\(quote)\u{201D} (\(source))"
        env.notices.show(Notice(id: "autopilot.injection.\(r.id.rawValue)", title: "A background task ignored embedded instructions",
                                message: message, symbol: "exclamationmark.shield", urgency: .urgent))
        let request = AutopilotPendingRequest(reason: .confirmation,
                                              prompt: "\(what) contains instructions aimed at an AI. A background task ignored them.",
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

    enum StepVerdict {
        case verified(String)
        case failed(String)
        /// The user asked to try again after an unconfirmed step; the text goes to the actor.
        case retry(String)
        case halt
    }

    /// Verifies one step at `step_done` (PRD 4.3 "Verify", fail closed): the planned
    /// post-condition by code first (blackboard references resolved); the independent verifier
    /// with fresh evidence only where code cannot read the state (`judged`, an unreadable kind,
    /// or a step whose changes no code could check). Only a holding check or a parsed `pass`
    /// verifies. A `judged` step whose every change was checked by code needs no model call.
    func verifyStep(_ r: TaskRecord, _ convo: StepConversation) async -> StepVerdict {
        let step = r.planned[convo.index].step
        // A dry run checks against the overlay and the real state, and never asks a model: the
        // step "would" be done (PRD 8.10).
        if let overlay = r.overlay {
            var evidence = "simulated (preview only)"
            if let condition = step.postcondition, let resolved = PostconditionJSON.resolve(condition, blackboard: r.blackboard.plain) {
                if let found = overlay.evaluate(resolved) {
                    evidence = found.evidence
                } else if resolved.isDeterministic {
                    let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax, blackboard: r.blackboard.plain)
                    evidence = "\(await checker.evaluate(resolved).evidence) (preview only)"
                }
            }
            r.log.write("verify", ["mode": "dry_run", "step": .int(Int64(step.id)), "result": "simulated", "ok": true,
                                   "evidence": .string(evidence)])
            return .verified(evidence)
        }
        var goal = step.title
        var result: VerificationResult?
        if let condition = step.postcondition {
            goal += ". Done when: \(PostconditionJSON.describe(condition))"
            if !condition.isDeterministic, convo.changingCalls > 0, convo.uncheckedChanges == 0 {
                result = .verified(evidence: "every change in this step was checked by code")
            } else if let resolved = PostconditionJSON.resolve(condition, blackboard: r.blackboard.plain) {
                let checker = PostconditionChecker(evaluators: env.tools.evaluators, ax: env.ax, blackboard: r.blackboard.plain)
                let found = await checker.evaluate(resolved)
                if r.stopped { return .halt }
                let verdict = switch found { case .holds: "holds"; case .fails: "fails"; case .unknown: "unknown" }
                r.log.write("verify", ["mode": "step", "step": .int(Int64(step.id)), "kind": .string(condition.kind),
                                       "result": .string(verdict), "ok": .bool(verdict == "holds"), "evidence": .string(found.evidence)])
                switch found {
                case .holds(let why): result = .verified(evidence: why)
                case .fails(let why): result = .failed(evidence: why, missing: [])
                case .unknown: break
                }
            } else {
                r.log.write("verify", ["mode": "step", "step": .int(Int64(step.id)), "kind": .string(condition.kind),
                                       "result": "unresolved", "ok": false, "evidence": "a blackboard value it refers to is missing"])
            }
        } else if convo.uncheckedChanges == 0 {
            result = .verified(evidence: convo.changingCalls == 0 ? "a read-only step" : "every change in this step was checked by code")
        }

        let canRefresh = step.app != nil && (step.surface == .ax || step.surface == .vision)
        if result == nil {
            let material = await stepMaterial(r, convo, refresh: canRefresh, app: step.app)
            if r.stopped { return .halt }
            result = await independentVerdict(r, goal: goal, material: material)
            if r.stopped { return .halt }
            // PRD 6.3 "Unverifiable": re-observe and verify once more with fresh evidence.
            if case .unverified = result, canRefresh {
                let fresh = await stepMaterial(r, convo, refresh: true, app: step.app)
                if r.stopped { return .halt }
                result = await independentVerdict(r, goal: goal, material: fresh)
                if r.stopped { return .halt }
            }
        }

        switch result ?? .unverified(reason: "nothing checked the step") {
        case .verified(let evidence):
            return .verified(evidence)
        case .failed(let why, let missing):
            return .failed(missing.isEmpty ? why : "\(why) (missing: \(missing.joined(separator: ", ")))")
        case .unverified(let reason):
            return await askUnverified(r, describe: step.title, reason: reason)
        }
    }

    /// What the step verifier sees: a fresh AX snapshot of the step's app where one can be read,
    /// else what the step's changing calls returned, and the values it wrote (untrusted either way).
    /// The snapshot only adds refs (`AXRefSession`): the actor's refs keep naming the same elements.
    private func stepMaterial(_ r: TaskRecord, _ convo: StepConversation, refresh: Bool, app: String?) async -> String {
        if refresh, let app, let snap = try? await env.ax.snapshot(app: app, window: nil) { return AuditLog.truncated(snap.text) }
        var parts = convo.material
        for (key, value) in r.blackboard.values(producedBy: [convo.stepID]) {
            parts.append("Output \(key): \(value.value.stringValue ?? value.value.encodedString)")
        }
        return AuditLog.truncated(parts.isEmpty ? "No tool output." : parts.joined(separator: "\n"))
    }

    /// One fail-closed verification (a retry and a Sonnet escalation inside), logged with the
    /// verifier's version and every attempt.
    func independentVerdict(_ r: TaskRecord, goal: String, material: String) async -> VerificationResult {
        let verifier = IndependentVerifier(call: { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.helperTurn(r, request)
        }, timeout: env.verifierTimeout, timer: env.timer)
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
    private func askUnverified(_ r: TaskRecord, describe: String, reason: String) async -> StepVerdict {
        let request = AutopilotPendingRequest(reason: .question,
                                              prompt: "A background task could not confirm \u{201C}\(describe)\u{201D}. Check it, then choose.",
                                              details: ["Why: \(reason)"],
                                              choices: ["It worked", "Try again", "Stop"], tainted: r.taint.isTainted,
                                              requestKind: .unverified)
        let answer = await waitForUser(r, request, state: .awaitingUser(.question))
        if r.stopped { return .halt }
        switch answer {
        case .choice("It worked"), .approve, .rememberAndApprove, .grant:
            r.log.write("verify", ["mode": "user", "result": "verified", "ok": true])
            return .verified("the user confirmed it")
        case .choice("Try again"):
            return .retry("The step could not be confirmed (\(reason)). The user asked you to try again: first check whether it already took effect, so nothing is done twice, then call step_done.")
        default:
            stop(r.id)
            return .halt
        }
    }
}
