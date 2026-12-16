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
        if rule.trust != nil {
            switch trustVerdict(rule) {
            case .trusted: break
            case .untrusted: rule.trust = nil
            case .unverifiable:
                // Its script cannot be read now: trust stays unless something besides the script changed.
                if rules[index].trustHash(scriptDigests: []) != rule.trustHash(scriptDigests: []) { rule.trust = nil }
            }
        }
        if rule.enabled, requiresTrust(rule), rule.confirm == .none, trustVerdict(rule) == .untrusted { rule.enabled = false }
        rules[index] = rule
        cancelPendingConfirmation(rule.id)   // the question was about the rule as it was
        persist()
        reconcile()
    }

    public func delete(_ id: String) {
        rules.removeAll { $0.id == id }
        runStarts.removeValue(forKey: id)
        cancelPendingConfirmation(id)
        persist()
        reconcile()
    }

    func disable(_ id: String) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].enabled = false
        cancelPendingConfirmation(id)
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
            cancelPendingConfirmation(id)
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
        if requiresTrust(rule), rule.confirm == .none, trustVerdict(rule) == .untrusted { return .needsTrust }
        rules[index].enabled = true
        persist()
        reconcile()
        return .enabled
    }

    /// Records the user's one-time trust for the rule as it is now.
    @discardableResult
    public func trust(_ id: String) -> EnableResult {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return .notFound }
        // Trust binds to the script's content: there is nothing to trust while it cannot be read.
        if hasUnresolvedScript(rules[index]) { return .needsSetup(["Its script cannot be found (the Launcher must be on)"]) }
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

    public func isTrusted(_ rule: Rule) -> Bool { trustVerdict(rule) == .trusted }

    /// Whether the user's trust still covers the rule. `unverifiable`: the rule has trust, a script
    /// it runs cannot be resolved right now (the Launcher is off, or the file is gone) and the
    /// hash differs only for that reason; the rule cannot run, but its trust is neither withdrawn
    /// nor is the rule switched off.
    public enum TrustVerdict: Equatable { case trusted, untrusted, unverifiable }

    public func trustVerdict(_ rule: Rule) -> TrustVerdict {
        guard let trust = rule.trust else { return .untrusted }
        if trust.hash == rule.trustHash(scriptDigests: scriptDigests(of: rule)) { return .trusted }
        return hasUnresolvedScript(rule) ? .unverifiable : .untrusted
    }

    func hasUnresolvedScript(_ rule: Rule) -> Bool {
        rule.actions.contains { $0.verb == "launcher.runScript" && scriptFile(of: $0) == nil }
    }

    /// The file `launcher.runScript` runs for an action: its `script` parameter is a script's name,
    /// resolved by the Launcher through `AppContext.scriptResolver`. Nil when it names nothing.
    func scriptFile(of action: ActionSpec) -> URL? {
        guard action.verb == "launcher.runScript", case .text(let name)? = action.params["script"] else { return nil }
        return context.scriptResolver?.scriptFileURL(named: name)
    }

    /// SHA-256 of the script file behind every `launcher.runScript` action, in action order. A name
    /// that resolves to no file digests as unresolved, so trust ends when a file appears or goes.
    func scriptDigests(of rule: Rule) -> [String] {
        rule.actions.filter { $0.verb == "launcher.runScript" }.map { action in
            scriptFile(of: action).map(cachedDigest) ?? "unresolved"
        }
    }

    /// `scripts.digest` for `url`, reused while the file's modification date and size are unchanged.
    private func cachedDigest(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let modified = attributes?[.modificationDate] as? Date, let size = (attributes?[.size] as? NSNumber)?.intValue else {
            return scripts.digest(url)
        }
        if let hit = digestCache[url.path], hit.modified == modified, hit.size == size { return hit.digest }
        let digest = scripts.digest(url)
        digestCache[url.path] = CachedDigest(modified: modified, size: size, digest: digest)
        return digest
    }

    func withdrawInvalidTrust() {
        var changed = false
        for index in rules.indices where rules[index].enabled {
            let rule = rules[index]
            // Only a rule whose trust is gone or whose resolved script changed is switched off; one whose
            // script cannot be resolved now (Launcher off) keeps its trust and is skipped when it fires.
            if requiresTrust(rule), rule.confirm == .none, trustVerdict(rule) == .untrusted {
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
        if requiresTrust(rule), rule.confirm == .none {
            switch trustVerdict(rule) {
            case .trusted: break
            case .untrusted: return .needsTrust
            case .unverifiable: return .unavailable("its script cannot be found")
            }
        }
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

    /// The verbs of every feature that is on (including `autopilot.runSaved` while Autopilot is on).
    public func availableActions() -> [ActionEntry] {
        context.verbs.all.map {
            ActionEntry(id: $0.id, title: $0.title, parameters: $0.parameters, effect: $0.effect([:]))
        }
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
