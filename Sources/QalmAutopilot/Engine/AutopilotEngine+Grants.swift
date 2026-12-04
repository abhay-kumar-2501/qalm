import Foundation
import QalmCore

/// Autonomy levels, grants, rate limits and receipts (PRD 8.1, 8.2, 9.5): phase 2a.
extension AutopilotEngine {
    // MARK: - AutopilotControlling (the user's clicks only)

    public var grants: [AutonomyGrant] { env.grants.grants }

    /// Called by the Settings pane and the grant sheet. The model never reaches this: no tool
    /// gets the store, and model output is only ever tool calls.
    @discardableResult public func saveGrant(_ grant: AutonomyGrant) -> String? {
        let refused = env.grants.save(grant)
        env.log.info("grant \(grant.actionClass.rawValue) \(refused == nil ? "saved" : "refused")", category: "autopilot")
        return refused
    }

    public func revokeGrant(id: String) { env.grants.revoke(id: id) }

    public func setAutonomy(_ level: AutonomyLevel, for id: TaskID) {
        guard let r = record(id), !r.state.isFinished else { return }
        r.submission.autonomy = level
        r.snapshot.autonomy = level
        r.log.write("autonomy", ["level": .int(Int64(level.rawValue)), "source": "plan card"])
        checkpoint(r)
        publish()
    }

    public func receipt(for id: TaskID) async -> AutopilotReceipt? { record(id)?.snapshot.receipt }

    // MARK: - Level

    /// The task's level: the plan card's override, else the global setting.
    func autonomy(_ r: TaskRecord) -> AutonomyLevel {
        r.submission.autonomy ?? env.settings.get(.autopilotAutonomyLevel)
    }

    // MARK: - Grant requests

    /// Input keys that name recipients.
    static let recipientKeys: Set<String> = ["to", "cc", "bcc", "recipient", "recipients", "address", "addresses", "attendees"]
    /// Tools whose `reply_to_message_id` makes the recipient the original sender (enforced by the tool).
    static let replyTools: Set<String> = ["mail_send"]

    /// What a grant would have to cover for this call.
    func grantRequest(_ actionClass: ActionClass, toolName: String, input: JSON, apps: [String], paths: [URL]) -> GrantRequest {
        let object = input.objectValue ?? [:]
        var recipients: [String] = []
        for (key, value) in object where Self.recipientKeys.contains(key) {
            for s in TaintTracker.strings(in: value) {
                for e in TaintTracker.entities(in: s) where e.contains("@") && !recipients.contains(e) { recipients.append(e) }
            }
        }
        let attachments = object["attachments"].map { TaintTracker.strings(in: $0) } ?? []
        let sites = TaintTracker.strings(in: input).compactMap { s -> String? in
            guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url.host?.lowercased()
        }
        let attachmentPaths = Set(attachments)
        let itemPaths = paths.filter { !attachmentPaths.contains($0.path) }
        let now = env.now()
        let ages: [Double?] = itemPaths.map { url in
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return date.map { now.timeIntervalSince($0) / 86_400 }
        }
        let replyID = object["reply_to_message_id"]?.stringValue ?? ""
        // A reply with copies goes beyond the original sender: it is not "reply to sender only".
        let copies = ["cc", "bcc"].contains { !(object[$0]?.arrayValue ?? []).isEmpty }
        return GrantRequest(actionClass: actionClass, apps: apps, sites: Array(NSOrderedSet(array: sites)) as? [String] ?? sites,
                            paths: itemPaths, shortcut: toolName == "shortcuts_run" ? object["name"]?.stringValue : nil,
                            recipients: recipients, attachments: attachments, itemCount: max(1, itemPaths.count),
                            ageDays: ages, replyToSender: Self.replyTools.contains(toolName) && !replyID.isEmpty && !copies)
    }

    /// The task's view for the grant check.
    func grantContext(_ r: TaskRecord, input: JSON, rule: RuleOfTwo? = nil) -> GrantContext {
        let store = env.grants
        let now = env.now()
        let usesToday = Dictionary(uniqueKeysWithValues: store.grants.map { ($0.id, store.usesToday(id: $0.id, at: now)) })
        let places = Set(env.settings.get(.autopilotPlaces).filter { $0.kind == .contact }.map { $0.target.lowercased() })
        let cache = r.contactCache
        return GrantContext(autonomy: overlayLevel(r), taintedValues: r.taint.flagged(in: input),
                            injectionConfirmed: r.injectionConfirmed, entry: r.submission.entry, ruleOfTwo: rule?.holds ?? false,
                            untrustedInfluence: rule?.untrustedInfluence ?? false,
                            itemsThisTask: r.grantItems, usesToday: { usesToday[$0] ?? 0 },
                            isContact: { places.contains($0.lowercased()) || cache[$0.lowercased()] == true }, now: now)
    }

    /// The level grants are judged at: a dry run reports what its real run would do.
    func overlayLevel(_ r: TaskRecord) -> AutonomyLevel {
        r.overlay != nil ? reportingLevel(r) : autonomy(r)
    }

    /// Records one use of a grant: the store's count, the task, the audit log and the receipt.
    func useGrant(_ r: TaskRecord, _ grant: AutonomyGrant, request: GrantRequest, toolName: String, describe: String) {
        let used = env.grants.recordUse(id: grant.id, at: env.now()) ?? grant
        r.grantsUsed.append(used)
        r.grantItems[grant.id, default: 0] += request.itemCount
        let summary = used.summary(appName: appName)
        r.log.write("grant_used", ["grant": .string(used.id), "class": .string(used.actionClass.rawValue),
                                   "summary": .string(summary), "tool": .string(toolName), "describe": .string(describe),
                                   "uses": .int(Int64(used.uses))])
        r.receiptOutward.append("\(used.actionClass.receiptVerb) without asking, under your grant \u{2018}\(summary)\u{2019}: \(describe)")
    }

    /// The user pressed "Always allow…" and saved the sheet: the grant is stored only if it is
    /// for this very confirmation's class and passes validation. Returns why it was not stored.
    func acceptGrant(_ r: TaskRecord, _ grant: AutonomyGrant, expected: ActionClass, describe: String) -> String? {
        guard grant.actionClass == expected else {
            r.log.write("grant_refused", ["class": .string(grant.actionClass.rawValue), "reason": "not the class of this confirmation"])
            return "The grant is for \(grant.actionClass.rawValue), not \(expected.rawValue)."
        }
        var grant = grant
        if grant.origin.isEmpty { grant.origin = "Confirmation card: \(describe)" }
        if let why = env.grants.save(grant) {
            r.log.write("grant_refused", ["class": .string(grant.actionClass.rawValue), "reason": .string(why)])
            return why
        }
        r.log.write("grant_created", ["grant": .string(grant.id), "class": .string(grant.actionClass.rawValue),
                                      "summary": .string(grant.summary(appName: appName)), "origin": .string(grant.origin)])
        return nil
    }

    // MARK: - Rate limits

    /// Applies the PRD 8.2 rate limits to a call about to run. False when the call must not run
    /// (declined, or the task ended).
    func enforceRateLimits(_ r: TaskRecord, effect: ToolEffect, fileOps: Int, describe: String) async -> Bool {
        let limits = RateLimits(settings: env.settings)
        while true {
            let decision = rateLimiter.check(outward: effect == .outward, fileOps: fileOps, taskOutward: r.outwardCount,
                                             taskFileOps: r.fileOps, fileOpsApproved: r.fileOpsApproved,
                                             limits: limits, now: env.now())
            switch decision {
            case .ok:
                if effect == .outward {
                    r.outwardCount += 1
                    rateLimiter.recordOutward(at: env.now())
                }
                r.fileOps += fileOps
                return true
            case .wait(let seconds):
                r.log.write("rate_limit", ["kind": "perMinute", "wait_s": .double(seconds)])
                stopActiveClock(r)
                setState(r, .waiting(.rateLimited))
                r.snapshot.currentActivity = "Waiting: at most \(limits.outwardPerMinute) outward actions a minute"
                publish()
                do { try await env.sleep(.milliseconds(Int(seconds * 1000))) } catch { return false }
                if r.stopped { return false }
                setActive(r)
            case .overLimit(let why):
                r.log.write("rate_limit", ["kind": "outward", "reason": .string(why)])
                let request = AutopilotPendingRequest(reason: .confirmation, prompt: "\(describe)? \(why)",
                                                      details: ["Rate limits are in Settings > Background tasks > Autonomy. No grant skips them."],
                                                      choices: ["Allow", "Decline"], tainted: r.taint.isTainted)
                let answer = await waitForUser(r, request, state: .awaitingUser(.confirmation))
                if r.stopped { return false }
                guard Self.isYes(answer, yes: "Allow") else { return false }
                if effect == .outward {
                    r.outwardCount += 1
                    rateLimiter.recordOutward(at: env.now())
                }
                r.fileOps += fileOps
                return true
            case .bulkPreview(let why):
                r.log.write("rate_limit", ["kind": "fileOps", "reason": .string(why)])
                let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Bulk preview: \(describe)? \(why)",
                                                      details: [describe], choices: ["Allow", "Decline"], tainted: r.taint.isTainted)
                let answer = await waitForUser(r, request, state: .awaitingUser(.confirmation))
                if r.stopped { return false }
                guard Self.isYes(answer, yes: "Allow") else { return false }
                r.fileOpsApproved = r.fileOps + fileOps
            }
        }
    }

    /// File operations a call performs: its paths, for a changing file tool.
    static func fileOperations(toolName: String, effect: ToolEffect, paths: [URL]) -> Int {
        guard toolName.hasPrefix("files_"), effect >= .localReversible else { return 0 }
        return max(1, paths.count)
    }

    // MARK: - Receipt

    /// The receipt a finished task leaves (PRD 9.5).
    func makeReceipt(_ r: TaskRecord, outcome: AutopilotOutcome) -> AutopilotReceipt {
        if let overlay = r.overlay {
            // A dry run's receipt is its "what would happen" report (PRD 8.10).
            let report = overlay.report(costUSD: r.snapshot.costUSD)
            return AutopilotReceipt(done: ["Preview only: nothing was changed."] + report,
                                    outward: overlay.effects.filter { $0.tool == "mail_send" }.map(\.text),
                                    costUSD: r.snapshot.costUSD)
        }
        let done = r.stepSummaries.keys.sorted().compactMap { r.stepSummaries[$0] }
        var notDone: [String] = []
        if let plan = r.plan {
            notDone = plan.steps.filter { $0.status == .failed || $0.status == .skipped }.map { "\($0.title) (\($0.status.rawValue))" }
        }
        return AutopilotReceipt(done: done, notDone: notDone, outward: r.receiptOutward,
                                undoable: r.journal.isEmpty ? [] : ["Undo is available for this task's changes."],
                                notUndoable: r.receiptOutward.filter { $0.hasPrefix("Sent") || $0.hasPrefix("Submitted") || $0.hasPrefix("Posted") },
                                costUSD: r.snapshot.costUSD)
    }
}
