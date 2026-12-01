import CryptoKit
import Foundation
import QalmCore

// Rule management: editing, enabling, trust, import and export, status, and the pieces the
// editor needs (available triggers and actions).

/// Reads script files for trust. Read-only: a hash of the file, and its first lines for the sheet.
public struct ScriptInspector: Sendable {
    public var digest: @Sendable (URL) -> String
    public var firstLines: @Sendable (URL) -> String?

    public init(digest: @escaping @Sendable (URL) -> String, firstLines: @escaping @Sendable (URL) -> String?) {
        self.digest = digest
        self.firstLines = firstLines
    }

    public static let live = ScriptInspector(
        digest: { url in
            guard let data = try? Data(contentsOf: url) else { return "missing" }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        },
        firstLines: { url in
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            let text = String(decoding: data.prefix(2000), as: UTF8.self)
            return text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8).joined(separator: "\n")
        })
}

/// "Run a saved Autopilot task" (10B.3) goes through Core's `AutopilotControlling`, not a verb:
/// nobody else registers `autopilot.runSaved`, and the engine may not own verbs. It is treated
/// like a verb everywhere (listed in the editor, classed `outward`, described by Test run), so it
/// always needs the rule's trust confirmation; inside the run every Autopilot confirmation of
/// 10A.5 still applies because the task is submitted, planned and approved by Autopilot itself.
enum AutopilotAction {
    static let id = "autopilot.runSaved"

    @MainActor static func verb(context: AppContext) -> Verb {
        Verb(id: id, title: "Run Autopilot task", feature: .autopilot,
             parameters: [VerbParameter(name: "task", title: "Task", kind: .text)],
             effect: .outward,
             describe: { params in
                 "Would ask Autopilot to: \(params["task"]?.text ?? "") (Autopilot still asks before risky steps)"
             },
             run: { params, _ in
                 guard let task = params["task"]?.text, !task.trimmingCharacters(in: .whitespaces).isEmpty else {
                     return .failed("the task is empty")
                 }
                 let autopilot = context.autopilot
                 let taskID = autopilot.submit(instruction: task)
                 if let snapshot = autopilot.tasks.first(where: { $0.id == taskID }), snapshot.state.isFinished {
                     return .failed(snapshot.summary ?? "Autopilot could not start the task")
                 }
                 autopilot.approvePlan(taskID)
                 return .done("Autopilot task started")
             })
    }
}

public enum EnableResult: Equatable {
    case enabled
    /// The rule needs the trust sheet (or "ask every time") first.
    case needsTrust
    /// Missing pieces, in words: a layout name, a device, a permission, a verb that is off.
    case needsSetup([String])
    case notFound
}

public enum RuleStatus: Equatable {
    case off, active, paused, needsTrust
    case needsPermission(String)
    case unavailable(String)
    case rateLimited
    case waiting

    public var chip: String {
        switch self {
        case .off: "OFF"
        case .active: "ARMED"
        case .paused: "PAUSED"
        case .needsTrust: "NEEDS TRUST"
        case .needsPermission(let what): "NEEDS \(what.uppercased())"
        case .unavailable: "UNAVAILABLE"
        case .rateLimited: "RATE LIMITED"
        case .waiting: "ASKING"
        }
    }
}

public struct ActionEntry: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var parameters: [VerbParameter]
    public var effect: VerbEffect
}

extension AutomationEngine {
    // MARK: Editing

    public func rule(_ id: String) -> Rule? { rules.first { $0.id == id } }

    /// Adds a rule, always disabled and untrusted.
    @discardableResult
    public func add(_ rule: Rule) -> Rule {
        var rule = rule
        rule.enabled = false
        rule.trust = nil
        if rules.contains(where: { $0.id == rule.id }) { rule.id = UUID().uuidString }
        rules.append(rule)
        persist()
        return rule
    }

    /// Saves an edited rule. Any change to what the rule does withdraws trust, and a rule that
    /// then needs trust is switched off until the user trusts it again.
    public func update(_ edited: Rule) {
        guard let index = rules.firstIndex(where: { $0.id == edited.id }) else { return }
        var rule = edited
        if let trust = rule.trust, trust.hash != rule.trustHash(scriptDigests: scriptDigests(of: rule)) {
            rule.trust = nil
        }
        if rule.enabled, requiresTrust(rule), rule.confirm == .none, !isTrusted(rule) { rule.enabled = false }
        rules[index] = rule
        persist()
        reconcile()
    }

    public func delete(_ id: String) {
        rules.removeAll { $0.id == id }
        runStarts.removeValue(forKey: id)
        persist()
        reconcile()
    }

    func disable(_ id: String) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].enabled = false
        persist()
        reconcile()
    }

    func persist() {
        lastError = store.saveRules(rules)
    }

    // MARK: Enabling and trust

    @discardableResult
    public func setEnabled(_ id: String, _ enabled: Bool) -> EnableResult {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return .notFound }
        guard enabled else {
            rules[index].enabled = false
            persist()
            reconcile()
            return .enabled
        }
        let rule = rules[index]
        let problems = setupProblems(of: rule)
        if !problems.isEmpty {
            if let permission = TriggerCatalog.kind(rule.trigger.type)?.permission,
               context.permissions.status(permission) != .granted {
                context.permissions.request(permission)
            }
            return .needsSetup(problems)
        }
        if requiresTrust(rule), rule.confirm == .none, !isTrusted(rule) { return .needsTrust }
        rules[index].enabled = true
        persist()
        reconcile()
        return .enabled
    }

    /// Records the user's one-time trust for the rule as it is now.
    @discardableResult
    public func trust(_ id: String) -> EnableResult {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return .notFound }
        rules[index].trust = Trust(hash: rules[index].trustHash(scriptDigests: scriptDigests(of: rules[index])), date: now())
        persist()
        return setEnabled(id, true)
    }

    /// "Ask every time" instead of trust; switches the rule on if nothing else is missing.
    @discardableResult
    public func chooseAskEveryTime(_ id: String) -> EnableResult {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return .notFound }
        rules[index].confirm = .askEveryTime
        rules[index].trust = nil
        persist()
        return setEnabled(id, true)
    }

    /// Destructive or outward actions, a dangerous script, or an action whose verb is unknown.
    public func requiresTrust(_ rule: Rule) -> Bool {
        rule.actions.contains { action in
            guard let verb = verb(for: action.verb) else { return true }
            return verb.effect(action.params) != .benign
        }
    }

    public func isTrusted(_ rule: Rule) -> Bool {
        guard let trust = rule.trust else { return false }
        return trust.hash == rule.trustHash(scriptDigests: scriptDigests(of: rule))
    }

    /// SHA-256 of every script file the rule runs. Script verbs are those that take a file.
    func scriptDigests(of rule: Rule) -> [String] {
        var digests: [String] = []
        for action in rule.actions where action.verb == "launcher.runScript" {
            for key in action.params.keys.sorted() {
                if case .file(let url) = action.params[key] { digests.append(scripts.digest(url)) }
            }
        }
        return digests
    }

    func withdrawInvalidTrust() {
        var changed = false
        for index in rules.indices where rules[index].enabled {
            let rule = rules[index]
            if requiresTrust(rule), rule.confirm == .none, !isTrusted(rule) {
                rules[index].enabled = false
                changed = true
            }
        }
        if changed { persist() }
    }

    /// What is missing before the rule can be switched on (templates ask for these).
    public func setupProblems(of rule: Rule) -> [String] {
        var problems: [String] = []
        guard let kind = TriggerCatalog.kind(rule.trigger.type) else { return ["Unknown trigger \(rule.trigger.type)"] }
        for param in kind.params where param.isRequired {
            if (rule.trigger.params[param.key]?.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                problems.append("\(kind.title): \(param.title) is needed")
            }
        }
        switch kind.mode {
        case .clock, .interval, .idle: break
        default:
            for leaf in kind.leaves where sensors.descriptor(leaf) == nil {
                problems.append("\(leaf) is not available on this Mac")
            }
        }
        if let permission = kind.permission, context.permissions.status(permission) != .granted {
            problems.append("Needs the \(Self.permissionName(permission)) permission")
        }
        for condition in rule.conditions {
            if case .leaf(let leaf, _, _) = condition, sensors.descriptor(MetricID(leaf)) == nil {
                problems.append("Condition: \(leaf) is not available on this Mac")
            }
        }
        for action in rule.actions {
            guard let verb = verb(for: action.verb) else {
                problems.append("\(action.verb) is not available (its feature is off)")
                continue
            }
            problems += verb.validate(action.params).map { "\(verb.title): \($0)" }
            // A required text, choice or app left blank is a missing piece (templates ship them blank).
            for parameter in verb.parameters where parameter.isRequired {
                switch action.params[parameter.name] {
                case .text(let v)?, .choice(let v)?, .app(bundleID: let v)?:
                    if v.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(verb.title): \(parameter.title) is needed") }
                default: break
                }
            }
        }
        for leaf in rule.template.flatMap({ RuleTemplates.template($0) })?.requiredLeaves ?? [] where sensors.descriptor(leaf) == nil {
            problems.append("\(leaf) is not available on this Mac")
        }
        if rule.actions.isEmpty { problems.append("The rule has no actions") }
        return problems
    }

    static func permissionName(_ permission: Permission) -> String {
        switch permission {
        case .location: "Location"
        case .calendar: "Calendar"
        default: permission.rawValue
        }
    }

    /// The editor calls this when a trigger that needs a permission (Wi-Fi name: Location,
    /// calendar: Calendar) is chosen: the system prompt appears then, not at launch.
    public func requestPermissionIfNeeded(for kind: TriggerKind) {
        guard let permission = kind.permission, context.permissions.status(permission) != .granted else { return }
        context.permissions.request(permission)
    }

    // MARK: Status

    public func status(of rule: Rule) -> RuleStatus {
        guard rule.enabled else { return .off }
        if isPaused { return .paused }
        if waitingRuleIDs.contains(rule.id) { return .waiting }
        if let kind = TriggerCatalog.kind(rule.trigger.type), let permission = kind.permission,
           context.permissions.status(permission) != .granted {
            return .needsPermission(Self.permissionName(permission))
        }
        if requiresTrust(rule), rule.confirm == .none, !isTrusted(rule) { return .needsTrust }
        if let at = rateLimitedAt[rule.id], now().timeIntervalSince(at) < 600 { return .rateLimited }
        return .active
    }

    public func lastRun(of ruleID: String) -> RunLogEntry? {
        runLog.last { $0.ruleID == ruleID && Self.countsAsRun($0.result) }
    }

    public func triggerWords(_ rule: Rule) -> String {
        TriggerCatalog.kind(rule.trigger.type)?.words(for: rule.trigger) ?? rule.trigger.type
    }

    // MARK: What the editor offers

    /// Triggers whose leaf exists on this Mac. Timers are always offered.
    public func availableTriggers() -> [TriggerKind] {
        TriggerCatalog.all.filter { kind in
            switch kind.mode {
            case .clock, .interval, .idle: true
            default: kind.leaves.allSatisfy { sensors.descriptor($0) != nil }
            }
        }
    }

    /// Leaves a condition can compare: the catalogue of this Mac.
    public func availableLeaves() -> [MetricDescriptor] {
        sensors.catalog.sorted { $0.id < $1.id }
    }

    /// The verbs of every feature that is on, plus "Run Autopilot task".
    public func availableActions() -> [ActionEntry] {
        var entries = context.verbs.all.map {
            ActionEntry(id: $0.id, title: $0.title, parameters: $0.parameters, effect: $0.effect([:]))
        }
        if !entries.contains(where: { $0.id == AutopilotAction.id }) {
            let verb = AutopilotAction.verb(context: context)
            entries.append(ActionEntry(id: verb.id, title: verb.title, parameters: verb.parameters, effect: .outward))
        }
        return entries
    }

    // MARK: Import and export

    /// Rules as stored, with trust removed: an import never carries it.
    public func exportData() throws -> Data {
        try RulesCoding.encoder().encode(RulesFile(rules: rules.map { rule in
            var copy = rule
            copy.trust = nil
            return copy
        }))
    }

    /// Adds the rules of a file the user chose: disabled, untrusted, marked `imported`.
    @discardableResult
    public func importRules(_ data: Data) throws -> [Rule] {
        let incoming = try RulesCoding.decodeRules(data)
        var added: [Rule] = []
        for var rule in incoming {
            rule.enabled = false
            rule.trust = nil
            rule.createdBy = .imported
            if rule.id.isEmpty || rules.contains(where: { $0.id == rule.id }) { rule.id = UUID().uuidString }
            rules.append(rule)
            added.append(rule)
        }
        persist()
        return added
    }

    // MARK: Templates

    @discardableResult
    public func addTemplate(_ template: RuleTemplate) -> Rule {
        add(template.makeRule())
    }
}
