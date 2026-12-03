import Foundation
import QalmCore

/// The plan as data (PRD 4.3 "Plan"): what the planner returns, before the engine validates it.
struct PlanDraft: Sendable, Equatable {
    struct Step: Sendable, Equatable {
        var id: Int
        var title: String
        var surface: ToolSurface
        var app: String?
        var toolset: String
        var effect: ToolEffect
        var actionClass: ActionClass?
        var dependsOn: [Int]
        var produces: [String]
        var postcondition: Postcondition?
        var site: String?
    }

    var clarifications: [String]
    var assumptions: [String]
    var steps: [Step]
    var commitments: PlanCommitments
    var budgetProfile: String
}

/// The planner's request: system prompt, structured-output schema and the user message. The
/// planner gets the user's words and trusted facts about this Mac only, never untrusted content
/// (no tool results, no file, mail or page text).
enum PlannerPrompt {
    static let version = "qalm.plan/3.0"

    static let system = """
    You are the planner of Autopilot, a background agent in qalm on the user's Mac. You turn one task the user \
    typed into a plan as data. You do not act and you have no tools; step runners carry out each step later, each \
    with only the tool set you name for it.

    Rules:
    - At most 12 steps, in the order they run. Number them from the first id you are given. dependsOn lists only \
    earlier step ids whose outputs the step needs; produces names the blackboard keys the step writes (short \
    camelCase names such as thread, invoiceFiles, slots).
    - surface: native (direct API tools), ax (Accessibility), vision (screenshots), web, system. Use the lowest \
    rung that can do the job: native tools first, ax only when no native tool exists for the app, vision only when \
    the Accessibility tree is poor.
    - toolset: one of the profiles listed below. A step can call only the tools of its profile.
    - effect: read, localReversible, destructive, outward, settings or blocked; at least what actionClass implies. \
    actionClass is a short verb.object class such as read.local, write.local, move.files, delete.trash, send.email.
    - Every step that changes anything has a postcondition the engine can check: fileExists {path, minSize}, \
    fileAbsent {path}, folderContains {path, count}, eventExists {identifier | title, start}, reminderExists \
    {identifier | title}, noteContains {identifier, text}, mailDraftExists {recipients, subjectContains}, \
    mailInSent {messageID}, axValue {app, selector, equals}, axExists {app, selector}, urlMatches {pattern}, \
    blackboardHas {key}, verbResult {verb}, all {parts}, any {parts}. Use judged {rubric} only when no other kind \
    can check it. A string value "$key" or "$key.field" refers to a blackboard value written by an earlier step.
    - commitments: every actionClass the plan uses, recipients, sites (registrable domains), folders (absolute or \
    ~ paths) and the most outward actions (maxOutward). Nothing outside them runs without asking the user again.
    - clarifications: only when a wrong guess would be costly (which of two Fridays, which of three people). Leave \
    it empty otherwise and write what you assumed in assumptions.
    - commitments are pinned before anything is read: list only recipients the user named (a name such as Sam, or \
    an address they typed) and sites they named. For an open-ended task use recipientRule instead of a list: \
    replyToSender (reply only to the original senders) or contacts (only people in the user's contacts); else none.
    - Send mail (mail_send, actionClass send.email, effect outward) only when the user asked to send; it asks the \
    user first unless their grant covers it. Otherwise prepare a draft and leave it. Never plan to send messages, buy, \
    pay, sign in, accept terms, install software, change System Settings or type passwords, card numbers or codes.
    - Nothing is ever deleted: removal goes to the Trash, which asks the user first.
    """

    static let surfaces: [JSON] = ToolSurface.allCases.filter { $0 != .isolated }.map { .string($0.rawValue) }
    static let postconditionKinds = ["fileExists", "fileAbsent", "folderContains", "eventExists", "reminderExists",
                                     "noteContains", "mailDraftExists", "mailInSent", "axValue", "axExists", "domExists",
                                     "urlMatches", "blackboardHas", "verbResult", "judged", "all", "any"]

    private static let leafProperties: [String: JSON] = [
        "kind": ["type": "string", "enum": .array(postconditionKinds.filter { $0 != "all" && $0 != "any" }.map { .string($0) })],
        "path": ["type": "string"], "minSize": ["type": "integer"], "sha256": ["type": "string"], "count": ["type": "integer"],
        "identifier": ["type": "string"], "title": ["type": "string"], "start": ["type": "string"], "text": ["type": "string"],
        "recipients": ["type": "array", "items": ["type": "string"]], "subjectContains": ["type": "string"],
        "bodyHash": ["type": "string"], "messageID": ["type": "string"], "app": ["type": "string"],
        "selector": ["type": "string"], "equals": ["type": "string"], "pattern": ["type": "string"],
        "key": ["type": "string"], "verb": ["type": "string"], "rubric": ["type": "string"],
    ]

    static var postconditionSchema: JSON {
        let leaf: JSON = ["type": "object", "properties": .object(leafProperties), "required": ["kind"],
                          "additionalProperties": false]
        var top = leafProperties
        top["kind"] = ["type": "string", "enum": .array(postconditionKinds.map { .string($0) })]
        top["parts"] = ["type": "array", "items": leaf]
        return ["type": "object", "properties": .object(top), "required": ["kind"], "additionalProperties": false]
    }

    /// The plan schema (PRD 4.3), sent as `output_config.format`.
    static var schema: JSON {
        let strings: JSON = ["type": "array", "items": ["type": "string"]]
        let step: JSON = [
            "type": "object",
            "properties": [
                "id": ["type": "integer"],
                "title": ["type": "string"],
                "surface": ["type": "string", "enum": .array(surfaces)],
                "app": ["anyOf": [["type": "string"], ["type": "null"]]],
                "toolset": ["type": "string", "enum": .array(Toolsets.catalogue.map { .string($0) })],
                "effect": ["type": "string", "enum": .array(ToolEffect.allCases.map { .string($0.rawValue) })],
                "actionClass": ["type": "string"],
                "dependsOn": ["type": "array", "items": ["type": "integer"]],
                "produces": strings,
                "postcondition": ["anyOf": [postconditionSchema, ["type": "null"]]],
            ],
            "required": ["id", "title", "surface", "app", "toolset", "effect", "actionClass", "dependsOn", "produces", "postcondition"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "clarifications": strings,
                "assumptions": strings,
                "steps": ["type": "array", "items": step],
                "commitments": [
                    "type": "object",
                    "properties": ["actionClasses": strings, "recipients": strings, "sites": strings, "folders": strings,
                                   "maxOutward": ["type": "integer"], "spend": ["type": "string", "enum": ["none"]],
                                   "recipientRule": ["type": "string", "enum": ["none", "replyToSender", "contacts"]]],
                    "required": ["actionClasses", "recipients", "sites", "folders", "maxOutward", "spend", "recipientRule"],
                    "additionalProperties": false,
                ],
                "budget": [
                    "type": "object",
                    "properties": ["profile": ["type": "string", "enum": ["quick", "standard", "long"]]],
                    "required": ["profile"],
                    "additionalProperties": false,
                ],
            ],
            "required": ["clarifications", "assumptions", "steps", "commitments", "budget"],
            "additionalProperties": false,
        ]
    }

    /// One line per tool-set profile with the tools this Mac offers in it.
    static func capabilities(toolNames: [String], visionAvailable: Bool) -> String {
        Toolsets.catalogue.compactMap { profile in
            if profile == "vision" && !visionAvailable { return "- vision: not available (Screen Recording is off or screenshots are disabled)" }
            let members = toolNames.filter { Toolsets.contains(profile, tool: $0) }
            return "- \(profile): \(members.isEmpty ? "(no tools yet)" : members.joined(separator: ", "))"
        }.joined(separator: "\n")
    }

    /// The first user message of a planning conversation. Only trusted text: the user's words,
    /// settings and the capability list.
    static func request(instruction: String, today: Date, roots: [URL], capabilities: String, firstID: Int = 1,
                        done: [String] = [], failure: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        var lines = ["The user's words: \(instruction)", "",
                     "Today is \(formatter.string(from: today)).",
                     "Folders Autopilot may use: \(roots.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")).",
                     "", "Tool sets on this Mac:", capabilities]
        if !done.isEmpty {
            lines += ["", "Steps already done and verified (keep them; do not repeat them):"] + done
        }
        if let failure {
            lines += ["", "Re-plan the remaining work. What failed:", failure,
                      "Return only the remaining steps, numbered from \(firstID). Do not add apps, folders, sites, recipients or effect classes the task did not need; a wider plan asks the user again."]
        } else if firstID != 1 {
            lines.append("Number the steps from \(firstID).")
        }
        return lines.joined(separator: "\n")
    }
}

enum PlanParser {
    struct Failure: Error, Equatable { let text: String }

    /// Parses a structured-output plan. Types are checked strictly; missing optional members get
    /// their defaults.
    static func parse(_ text: String) -> Result<PlanDraft, Failure> {
        guard let root = (try? JSON.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)))?.objectValue else {
            return .failure(Failure(text: "The reply was not a JSON object matching the plan schema."))
        }
        guard let rawSteps = root["steps"]?.arrayValue else {
            return .failure(Failure(text: "The plan has no steps array."))
        }
        var steps: [PlanDraft.Step] = []
        for (index, raw) in rawSteps.enumerated() {
            guard let o = raw.objectValue else { return .failure(Failure(text: "Step \(index + 1) is not an object.")) }
            let label = "Step \(o["id"]?.intValue ?? index + 1)"
            guard let id = o["id"]?.intValue else { return .failure(Failure(text: "\(label) has no integer id.")) }
            guard let title = o["title"]?.stringValue, !title.isEmpty else { return .failure(Failure(text: "\(label) has no title.")) }
            let surfaceName = o["surface"]?.stringValue ?? "native"
            guard let surface = ToolSurface(rawValue: surfaceName) else {
                return .failure(Failure(text: "\(label): unknown surface \(surfaceName)."))
            }
            let effectName = o["effect"]?.stringValue ?? "read"
            guard let effect = ToolEffect(rawValue: effectName) else {
                return .failure(Failure(text: "\(label): unknown effect \(effectName)."))
            }
            let app = o["app"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let toolset = o["toolset"]?.stringValue ?? Toolsets.defaultToolset(app: app, surface: surface)
            var postcondition: Postcondition?
            if let rawCondition = o["postcondition"], rawCondition != .null {
                switch PostconditionJSON.parse(rawCondition) {
                case .success(let p): postcondition = p
                case .failure(let f): return .failure(Failure(text: "\(label): \(f.text)"))
                }
            }
            steps.append(PlanDraft.Step(
                id: id, title: title, surface: surface, app: app, toolset: toolset, effect: effect,
                actionClass: o["actionClass"]?.stringValue.flatMap { $0.isEmpty ? nil : ActionClass($0) },
                dependsOn: o["dependsOn"]?.arrayValue?.compactMap(\.intValue) ?? [],
                produces: o["produces"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                postcondition: postcondition, site: o["site"]?.stringValue))
        }
        let c = root["commitments"]?.objectValue ?? [:]
        let strings: (String) -> [String] = { c[$0]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        let commitments = PlanCommitments(
            actionClasses: Set(strings("actionClasses").map(ActionClass.init(rawValue:))),
            recipients: strings("recipients"),
            recipientRule: c["recipientRule"]?.stringValue.flatMap { $0 == "none" || $0.isEmpty ? nil : $0 },
            sites: Set(strings("sites").map { $0.lowercased() }),
            folders: strings("folders").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL },
            maxOutwardActions: c["maxOutward"]?.intValue ?? 0)
        return .success(PlanDraft(
            clarifications: root["clarifications"]?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? [],
            assumptions: root["assumptions"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            steps: steps, commitments: commitments,
            budgetProfile: root["budget"]?["profile"]?.stringValue ?? "standard"))
    }
}

/// The planner's `{kind, …}` post-condition objects (PRD 4.3 example) to and from `Postcondition`.
enum PostconditionJSON {
    static func parse(_ json: JSON) -> Result<Postcondition, PlanParser.Failure> {
        guard let o = json.objectValue, let kind = o["kind"]?.stringValue else {
            return .failure(.init(text: "a postcondition needs a kind."))
        }
        let s: (String) -> String? = { o[$0]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        func need(_ key: String) -> Result<String, PlanParser.Failure> {
            s(key).map { .success($0) } ?? .failure(.init(text: "the \(kind) postcondition needs \(key)."))
        }
        do {
            switch kind {
            case "fileExists": return .success(.fileExists(path: try need("path").get(), minSize: o["minSize"]?.intValue, sha256: s("sha256")))
            case "fileAbsent": return .success(.fileAbsent(path: try need("path").get()))
            case "folderContains": return .success(.folderContains(path: try need("path").get(), count: o["count"]?.intValue ?? 1))
            case "eventExists":
                guard s("identifier") != nil || s("title") != nil else { return .failure(.init(text: "eventExists needs identifier or title.")) }
                return .success(.eventExists(identifier: s("identifier"), title: s("title"), start: s("start").flatMap(date)))
            case "reminderExists":
                guard s("identifier") != nil || s("title") != nil else { return .failure(.init(text: "reminderExists needs identifier or title.")) }
                return .success(.reminderExists(identifier: s("identifier"), title: s("title")))
            case "noteContains": return .success(.noteContains(identifier: try need("identifier").get(), text: try need("text").get()))
            case "mailDraftExists":
                let recipients = o["recipients"]?.arrayValue?.compactMap(\.stringValue) ?? s("recipients").map { [$0] } ?? []
                return .success(.mailDraftExists(recipients: recipients, subjectContains: s("subjectContains"), bodyHash: s("bodyHash")))
            case "mailInSent": return .success(.mailInSent(messageID: try need("messageID").get()))
            case "axValue": return .success(.axValue(app: try need("app").get(), selector: try need("selector").get(), equals: o["equals"]?.stringValue ?? ""))
            case "axExists": return .success(.axExists(app: try need("app").get(), selector: try need("selector").get()))
            case "domExists":
                guard s("selector") != nil || s("text") != nil else { return .failure(.init(text: "domExists needs selector or text.")) }
                return .success(.domExists(selector: s("selector"), text: s("text")))
            case "urlMatches": return .success(.urlMatches(pattern: try need("pattern").get()))
            case "blackboardHas": return .success(.blackboardHas(key: try need("key").get()))
            case "verbResult": return .success(.verbResult(verb: try need("verb").get()))
            case "judged": return .success(.judged(rubric: try need("rubric").get()))
            case "all", "any":
                guard let raw = o["parts"]?.arrayValue, !raw.isEmpty else { return .failure(.init(text: "\(kind) needs parts.")) }
                let parts = try raw.map { try parse($0).get() }
                return .success(kind == "all" ? .all(parts) : .any(parts))
            default:
                return .failure(.init(text: "unknown postcondition kind \(kind)."))
            }
        } catch let failure as PlanParser.Failure {
            return .failure(failure)
        } catch {
            return .failure(.init(text: "the postcondition could not be read."))
        }
    }

    static func date(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: text) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    static func json(_ p: Postcondition) -> JSON {
        func o(_ kind: String, _ fields: [String: JSON?]) -> JSON {
            var out: [String: JSON] = ["kind": .string(kind)]
            for (k, v) in fields { if let v { out[k] = v } }
            return .object(out)
        }
        let str: (String?) -> JSON? = { $0.map { .string($0) } }
        switch p {
        case .fileExists(let path, let minSize, let sha): return o("fileExists", ["path": .string(path), "minSize": minSize.map { .int(Int64($0)) }, "sha256": str(sha)])
        case .fileAbsent(let path): return o("fileAbsent", ["path": .string(path)])
        case .folderContains(let path, let count): return o("folderContains", ["path": .string(path), "count": .int(Int64(count))])
        case .eventExists(let id, let title, let start): return o("eventExists", ["identifier": str(id), "title": str(title), "start": str(start.map { ISO8601DateFormatter().string(from: $0) })])
        case .reminderExists(let id, let title): return o("reminderExists", ["identifier": str(id), "title": str(title)])
        case .noteContains(let id, let text): return o("noteContains", ["identifier": .string(id), "text": .string(text)])
        case .mailDraftExists(let r, let subject, let hash): return o("mailDraftExists", ["recipients": .array(r.map { .string($0) }), "subjectContains": str(subject), "bodyHash": str(hash)])
        case .mailInSent(let id): return o("mailInSent", ["messageID": .string(id)])
        case .axValue(let app, let sel, let eq): return o("axValue", ["app": .string(app), "selector": .string(sel), "equals": .string(eq)])
        case .axExists(let app, let sel): return o("axExists", ["app": .string(app), "selector": .string(sel)])
        case .domExists(let sel, let text): return o("domExists", ["selector": str(sel), "text": str(text)])
        case .urlMatches(let pattern): return o("urlMatches", ["pattern": .string(pattern)])
        case .blackboardHas(let key): return o("blackboardHas", ["key": .string(key)])
        case .verbResult(let verb): return o("verbResult", ["verb": .string(verb)])
        case .judged(let rubric): return o("judged", ["rubric": .string(rubric)])
        case .all(let parts): return o("all", ["parts": .array(parts.map(json))])
        case .any(let parts): return o("any", ["parts": .array(parts.map(json))])
        }
    }

    /// The post-condition in words, for the step brief and the verifier's goal.
    static func describe(_ p: Postcondition) -> String {
        switch p {
        case .fileExists(let path, let minSize, _): return "\(path) exists" + (minSize.map { " with at least \($0) bytes" } ?? "")
        case .fileAbsent(let path): return "\(path) is gone"
        case .folderContains(let path, let count): return "\(path) holds at least \(count) items"
        case .eventExists(let id, let title, _): return "a calendar event \(title ?? id ?? "") exists"
        case .reminderExists(let id, let title): return "a reminder \(title ?? id ?? "") exists"
        case .noteContains(let id, let text): return "note \(id) contains \u{201C}\(text)\u{201D}"
        case .mailDraftExists(let r, let subject, _): return "a mail draft to \(r.joined(separator: ", "))\(subject.map { " about \u{201C}\($0)\u{201D}" } ?? "") exists"
        case .mailInSent(let id): return "message \(id) is in Sent"
        case .axValue(let app, let sel, let eq): return "\(sel) in \(app) holds \u{201C}\(eq)\u{201D}"
        case .axExists(let app, let sel): return "\(sel) exists in \(app)"
        case .domExists(let sel, let text): return "the page shows \(sel ?? text ?? "")"
        case .urlMatches(let pattern): return "the page address matches \(pattern)"
        case .blackboardHas(let key): return "the value \(key) is written with step_done"
        case .verbResult(let verb): return "the verb \(verb) reports success"
        case .judged(let rubric): return rubric
        case .all(let parts): return parts.map(describe).joined(separator: "; and ")
        case .any(let parts): return parts.map(describe).joined(separator: "; or ")
        }
    }

    /// Replaces `$key` and `$key.field` strings with blackboard values. Nil when a reference
    /// cannot be resolved (the check then cannot be read, so it is not a pass).
    static func resolve(_ p: Postcondition, blackboard: [String: JSON]) -> Postcondition? {
        var missing = false
        func r(_ s: String) -> String {
            guard s.hasPrefix("$") else { return s }
            let path = s.dropFirst().split(separator: ".").map(String.init)
            guard let key = path.first, var value = blackboard[key] else { missing = true; return s }
            for field in path.dropFirst() {
                guard let next = value[field] else { missing = true; return s }
                value = next
            }
            if let text = value.stringValue { return text }
            if let n = value.intValue { return String(n) }
            missing = true
            return s
        }
        func ro(_ s: String?) -> String? { s.map(r) }
        func walk(_ p: Postcondition) -> Postcondition {
            switch p {
            case .fileExists(let path, let minSize, let sha): return .fileExists(path: r(path), minSize: minSize, sha256: ro(sha))
            case .fileAbsent(let path): return .fileAbsent(path: r(path))
            case .folderContains(let path, let count): return .folderContains(path: r(path), count: count)
            case .eventExists(let id, let title, let start): return .eventExists(identifier: ro(id), title: ro(title), start: start)
            case .reminderExists(let id, let title): return .reminderExists(identifier: ro(id), title: ro(title))
            case .noteContains(let id, let text): return .noteContains(identifier: r(id), text: r(text))
            case .mailDraftExists(let rs, let subject, let hash):
                let expanded = rs.flatMap { item -> [String] in
                    guard item.hasPrefix("$"), let key = item.dropFirst().split(separator: ".").first,
                          let list = blackboard[String(key)]?.arrayValue, !item.contains(".") else { return [r(item)] }
                    return list.compactMap(\.stringValue)
                }
                return .mailDraftExists(recipients: expanded, subjectContains: ro(subject), bodyHash: ro(hash))
            case .mailInSent(let id): return .mailInSent(messageID: r(id))
            case .axValue(let app, let sel, let eq): return .axValue(app: r(app), selector: r(sel), equals: r(eq))
            case .axExists(let app, let sel): return .axExists(app: r(app), selector: r(sel))
            case .domExists(let sel, let text): return .domExists(selector: ro(sel), text: ro(text))
            case .urlMatches(let pattern): return .urlMatches(pattern: r(pattern))
            case .blackboardHas, .verbResult, .judged: return p
            case .all(let parts): return .all(parts.map(walk))
            case .any(let parts): return .any(parts.map(walk))
            }
        }
        let resolved = walk(p)
        return missing ? nil : resolved
    }
}
