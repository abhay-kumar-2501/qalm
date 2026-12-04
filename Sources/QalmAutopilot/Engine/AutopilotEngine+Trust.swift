import Foundation
import QalmCore

/// The trust layer of phase 2b (PRD 8.4 to 8.6, 8.10): plan pinning, argument taint labels, the
/// rule of two, the quarantined reader, hand-offs and dry runs.
extension AutopilotEngine {
    // MARK: - Dry run (PRD 8.10)

    /// The task's overlay when it is a dry run: "Preview only" on the submission, or level 0.
    func dryRunOverlay(_ r: TaskRecord) -> DryRunOverlay? {
        guard r.submission.dryRun || autonomy(r) == .suggest else { return nil }
        if r.overlay == nil {
            r.overlay = DryRunOverlay()
            r.log.write("dry_run", ["level": .int(Int64(autonomy(r).rawValue)), "preview_only": .bool(r.submission.dryRun)])
        }
        return r.overlay
    }

    /// The level whose verdicts a dry run reports as "would ask": the task's own, or level 2
    /// for a level 0 task.
    func reportingLevel(_ r: TaskRecord) -> AutonomyLevel {
        let level = autonomy(r)
        return level == .suggest ? .confirmOutward : level
    }

    /// What a dry run would have done at the gate, in words for the report; nil when the call
    /// would just run.
    func dryRunNote(_ verdict: PolicyVerdict, grant: AutonomyGrant?) -> String? {
        if let grant { return "would run under your grant \u{2018}\(grant.summary(appName: appName))\u{2019}" }
        switch verdict {
        case .allow: return nil
        case .confirm(let why): return "would ask you first: \(why)"
        case .outOfScope(let why): return "would ask you first, outside the plan: \(why)"
        case .handover(let why): return "would need you: \(why)"
        case .askAccess(let app): return "would ask what a background task may do in \(appName(app))"
        case .refuse(let why): return "would be refused: \(why)"
        }
    }

    // MARK: - Trusted stores

    /// The task's trust view for pinning: the user's words, contacts the task looked up, confirmed
    /// named places, and addresses grants list.
    func trust(_ r: TaskRecord) -> Commitments.Trust {
        let taint = r.taint
        let cache = r.contactCache
        let names = r.nameAddresses
        let places = Set(env.settings.get(.autopilotPlaces).filter { $0.kind == .contact }.map { $0.target.lowercased() })
        let listed = Set(env.grants.grants.flatMap { $0.constraints.recipients ?? [] }.map { $0.lowercased() })
        return Commitments.Trust(
            isUserText: { taint.isUserText($0) },
            isTrustedAddress: { a in cache[a.lowercased()] == true || places.contains(a.lowercased()) || listed.contains(a.lowercased()) },
            addressesForName: { names[$0.lowercased()] ?? [] },
            isUserWord: { taint.isUserWord($0) },
            isUserSuffix: { taint.isUserSuffix($0) })
    }

    /// Looks up addresses in the contacts store once per task.
    func refreshContacts(_ r: TaskRecord, addresses: [String]) async {
        guard let directory = env.tools.trustedDirectory else { return }
        for a in addresses.map({ $0.lowercased() }) where r.contactCache[a] == nil {
            r.contactCache[a] = await directory.isContact(a)
        }
    }

    /// Resolves the names a plan commits to (the user typed "Sam") to contact addresses.
    func resolveCommittedNames(_ r: TaskRecord, _ commitments: PlanCommitments?) async {
        guard let directory = env.tools.trustedDirectory, let commitments else { return }
        for name in commitments.recipients where !name.contains("@") && r.nameAddresses[name.lowercased()] == nil {
            let found = await directory.addresses(named: name).map { $0.lowercased() }
            r.nameAddresses[name.lowercased()] = found
            for a in found { r.contactCache[a] = true }
        }
    }

    /// True for an address the task may treat as trusted (PRD 8.5 `trusted`).
    func isTrustedAddress(_ r: TaskRecord, _ value: String) -> Bool {
        trust(r).isTrustedAddress(value)
    }

    /// The untrusted source of a value, for widening cards ("mail: Invoice"); nil when the value
    /// is not in untrusted content.
    func provenance(_ r: TaskRecord, _ value: String) -> String? {
        let line = r.taint.flagged(in: .string(value)).first
        return line.flatMap { $0.components(separatedBy: " (from ").last.map { String($0.dropLast()) } }
    }

    // MARK: - Pinning (PRD 8.4)

    /// Pins a first plan's commitments before any tool runs (no untrusted content has been read).
    func pinCommitments(_ r: TaskRecord, _ plan: inout AutopilotPlan) async {
        guard let proposed = plan.commitments else { return }
        await resolveCommittedNames(r, proposed)
        let (pinned, dropped) = Commitments.pin(proposed, steps: plan.steps, trust: trust(r))
        plan.commitments = pinned
        plan.scope.commitments = pinned
        r.pinnedDropped = dropped
        r.log.write("commitments_pinned", ["action_classes": .array(pinned.actionClasses.map(\.rawValue).sorted().map { .string($0) }),
                                           "recipients": .array(pinned.recipients.map { .string($0) }),
                                           "recipient_rule": pinned.recipientRule.map { .string($0) } ?? .null,
                                           "sites": .array(pinned.sites.sorted().map { .string($0) }),
                                           "folders": .array(pinned.folders.map { .string($0.path) }),
                                           "max_outward": .int(Int64(pinned.maxOutwardActions)), "spend": "none",
                                           "dropped": .array(dropped.map { .string($0) })])
    }

    // MARK: - Labels and the rule of two (PRD 8.5)

    /// The call's argument labels. An engine tool (an Accessibility press, a screenshot click)
    /// acts on whatever the window shows, which its arguments do not describe: once the task is
    /// tainted, its outward or destructive calls always carry `untrusted:model`, whatever the
    /// arguments say (an `app: "Safari"` the user typed must not clear a Submit press).
    func argumentLabels(_ r: TaskRecord, input: JSON, engineTool: Bool = false, effect: ToolEffect = .read) -> [String: Set<TaintLabel>] {
        let trust = trust(r)
        var labels = r.taint.argumentLabels(in: input, isTrusted: { trust.isTrustedAddress($0) })
        if engineTool, r.taint.isTainted, effect >= .destructive, effect != .blocked {
            labels["(target)", default: []].insert(TaintLabel(kind: .untrusted, source: "model"))
        }
        return labels
    }

    // MARK: - Quarantined reader (PRD 8.5)

    /// Reads long fields of an untrusted tool output through the quarantined reader. Returns the
    /// output the actor sees instead (typed, capped values; the raw text dropped), or nil when
    /// nothing was long. A reader that fails passes nothing on (fail closed).
    func quarantine(_ r: TaskRecord, toolName: String, content: String, source: String, produces: [String]) async -> JSON? {
        guard let parsed = try? JSON.parse(content), var object = parsed.objectValue else { return nil }
        let fields = QuarantinedReader.longFields(toolName: toolName, output: parsed)
        guard !fields.isEmpty else { return nil }
        let schema = QuarantinedReader.schema(produces: produces)
        var extracted: [String: JSON] = [:]
        var failed: [String] = []
        for field in fields {
            guard let text = object[field]?.stringValue else { continue }
            object[field] = nil
            let request = QuarantinedReader.request(content: text, source: source, schema: schema)
            var reply: JSON?
            if let turn = try? await helperTurn(r, request) { reply = QuarantinedReader.parse(turn, schema: schema) }
            if r.stopped { return nil }
            r.log.write("reader", ["version": .string(QuarantinedReader.version), "source": .string(source), "field": .string(field),
                                   "schema": .string(schema.name), "chars": .int(Int64(text.count)), "ok": .bool(reply != nil)])
            if let reply {
                extracted[field] = reply
                r.taint.recordUntrustedValues(QuarantinedReader.values(reply), source: source)
            } else {
                failed.append(field)
            }
        }
        object["read_by"] = .string("the quarantined reader (\(schema.name)); the raw text was not passed on")
        object["extracted"] = .object(extracted)
        if !failed.isEmpty {
            object["unread"] = .string("The \(failed.joined(separator: ", ")) could not be read safely and is withheld. Work from the other fields, ask the user, or finish with outcome partial.")
        }
        return .object(object)
    }

    // MARK: - Hand-offs (PRD 5.2, 8.6)

    /// Pauses for a step the user must do (sign-in, 2FA, CAPTCHA, payment, a system dialog,
    /// terms), with a clear card and an urgent notice; resumes on Continue. An unattended run
    /// parks instead and never guesses.
    func handOff(_ r: TaskRecord, kind: HandoffKind, target: String?, reason: String?, details: [String],
                 actionClass: ActionClass? = nil, prompt engineText: String? = nil) async -> CallOutcome {
        // The engine's own words when it has them (a secure field, an error); else the table's.
        let prompt = engineText ?? kind.prompt(target: target)
        r.log.write("handoff", ["kind": .string(kind.rawValue), "target": target.map { .string($0) } ?? .null,
                                "reason": reason.map { .string(AuditLog.truncated($0, limit: 300)) } ?? .null])
        let noticeID = "autopilot.needsYou.\(r.id.rawValue)"
        env.notices.show(Notice(id: noticeID, title: "A background task needs you",
                                message: prompt, symbol: "hand.raised", urgency: .urgent))
        if r.submission.entry == .job {
            finalize(r, .partial, summary: "Parked at a step that needs you: \(prompt)")
            return .halt
        }
        var lines = details
        if let reason, !reason.isEmpty, reason != prompt, !lines.contains(reason) { lines.insert(reason, at: 0) }
        if engineText != nil { lines.append(kind.prompt(target: target)) }
        let request = AutopilotPendingRequest(reason: .handover, prompt: prompt, details: lines, choices: ["Continue", "End task"],
                                              tainted: r.taint.isTainted, actionClass: actionClass,
                                              requestKind: .handoff(kind: kind.rawValue))
        let answer = await waitForUser(r, request, state: .awaitingUser(.handover))
        // The user answered (or the task stopped): the "needs you" notice is stale, so it must not linger.
        env.notices.dismiss(id: noticeID)
        if r.stopped { return .halt }
        guard Self.isYes(answer, yes: "Continue") else {
            finalize(r, .partial, summary: "Ended at a step that needs you: \(prompt)")
            return .halt
        }
        r.log.write("handoff_done", ["kind": .string(kind.rawValue)])
        return .ok("The user did this part themselves (\(kind.rawValue)). Re-observe the current state, then continue with the rest of the step; do not try it again.")
    }

    /// The `handoff(kind, target)` control tool.
    func handleHandoffTool(_ input: JSON, _ r: TaskRecord) async -> CallOutcome {
        let kind = input["kind"]?.stringValue.flatMap(HandoffKind.init(rawValue:)) ?? .manual
        let target = input["target"]?.stringValue.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        let reason = input["reason"]?.stringValue.map { String($0.prefix(200)) }
        if dryRunOverlay(r) != nil {
            r.overlay?.record(.init(tool: "handoff", text: "Hand off to you: \(kind.prompt(target: target))", note: nil))
            return .ok("Preview only: in a real run the user would do this step themselves. Continue as if it were done.")
        }
        return await handOff(r, kind: kind, target: target, reason: reason, details: [])
    }

    /// Bundle IDs of the processes that host macOS permission and authentication prompts (PRD
    /// 8.6 "System permission or authentication dialog", default deny).
    nonisolated static let systemPromptHosts: Set<String> = ["com.apple.SecurityAgent", "com.apple.coreservices.uiagent",
                                                 "com.apple.CoreServicesUIAgent", "com.apple.LocalAuthentication.UIAgent",
                                                 "com.apple.UserNotificationCenter", "com.apple.accessibility.universalAccessAuthWarn",
                                                 "com.apple.tccd"]
}

/// Which hand-off a blocked control or a refusal reason is (PRD 8.6 table), from its words.
enum HandoffDetector {
    static func kind(for text: String, app: String? = nil) -> HandoffKind {
        if let app, AutopilotEngine.systemPromptHosts.contains(app) { return .systemDialog }
        let t = " " + AXClassifier.normalise(text).map { $0.isLetter || $0.isNumber ? $0 : " " }.split(separator: " ").joined(separator: " ") + " "
        func has(_ words: [String]) -> Bool { words.contains { t.contains(" \($0) ") } }
        if has(["captcha", "recaptcha", "hcaptcha", "robot", "human verification", "are you human", "challenge"]) { return .captcha }
        if has(["verification code", "one time code", "2fa", "two factor", "authentication code", "otp", "passcode", "code"]) { return .twoFactor }
        if has(["card", "card number", "cvv", "cvc", "payment", "pay", "buy", "purchase", "order", "checkout", "check out",
                "subscribe", "donate", "transfer", "book", "bezahlen", "kaufen", "payer", "acheter", "pagar", "comprar"]) { return .payment }
        if has(["password", "secure field", "sign in", "signin", "log in", "login", "credential", "credentials", "anmelden",
                "connexion", "iniciar sesion"]) { return .signIn }
        if has(["agree", "terms", "accept", "akzeptieren", "zustimmen", "accepter", "aceptar", "consent"]) { return .terms }
        if has(["permission", "authorize", "authorise", "allow", "trust", "install"]) { return .systemDialog }
        return .manual
    }
}
