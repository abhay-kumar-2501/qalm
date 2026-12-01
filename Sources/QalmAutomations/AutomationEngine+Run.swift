import Foundation
import QalmCore

// Test run (a dry run), Run now and the trust sheet. All three build their text from the same
// resolved parameters, so what Test run says is what Run now then does.

public struct TestReport: Equatable, Sendable {
    public struct ConditionLine: Equatable, Sendable {
        public var text: String
        public var holds: Bool
        public var detail: String
    }

    public struct ActionLine: Equatable, Sendable {
        public var verb: String
        public var title: String
        /// "Would switch output from MacBook Air Speakers to Sam's AirPods Pro", or why it cannot run.
        public var description: String
        public var problems: [String]
        public var effect: VerbEffect?
    }

    public var trigger: String
    public var conditions: [ConditionLine]
    public var conditionsHold: Bool
    public var actions: [ActionLine]
    /// Switching the rule on would first show the trust sheet.
    public var needsTrust: Bool
}

public struct TrustSheet: Equatable, Sendable {
    public struct ActionLine: Equatable, Sendable {
        public var title: String
        public var effect: VerbEffect?
        public var description: String
        /// Every parameter as written, `name: value`.
        public var parameters: [String]
    }

    public struct ScriptPreview: Equatable, Sendable {
        public var path: String
        public var firstLines: String
    }

    public var ruleName: String
    public var trigger: String
    public var conditions: [String]
    public var actions: [ActionLine]
    public var scripts: [ScriptPreview]

    /// The whole sheet as plain text (for the confirmation alert's detail view).
    public var plainText: String {
        var lines = ["WHEN \(trigger)"]
        lines += conditions.map { "AND \($0)" }
        for (i, action) in actions.enumerated() {
            lines.append("DO \(i + 1). \(action.title)" + (action.effect.map { $0 == .benign ? "" : " [\($0)]" } ?? " [unavailable]"))
            lines.append("   \(action.description)")
            lines += action.parameters.map { "   \($0)" }
        }
        for script in scripts {
            lines.append("SCRIPT \(script.path)")
            lines.append(script.firstLines)
        }
        return lines.joined(separator: "\n")
    }
}

extension AutomationEngine {
    // MARK: Test run

    /// A dry run: evaluates the conditions against current values and asks each verb to describe
    /// what it would do now. Calls no `run`, posts nothing, changes nothing.
    public func testRun(_ rule: Rule) async -> TestReport {
        let trigger = manualTriggerValue(for: rule)
        let env = conditionEnvironment(for: rule)
        let conditions = rule.conditions.map { condition -> TestReport.ConditionLine in
            let result = ConditionEvaluator.evaluate(condition, in: env)
            return .init(text: ConditionEvaluator.words(condition), holds: result.holds, detail: result.detail)
        }
        let resolver = templateResolver(trigger: trigger)
        var actions: [TestReport.ActionLine] = []
        for action in rule.actions {
            let params = resolver.resolve(action.params)
            guard let verb = verb(for: action.verb) else {
                actions.append(.init(verb: action.verb, title: action.verb, description: "Not available: its feature is off",
                                     problems: ["feature is off"], effect: nil))
                continue
            }
            let problems = verb.validate(params)
            let description = problems.isEmpty ? await verb.describe(params) : "Cannot run: " + problems.joined(separator: "; ")
            actions.append(.init(verb: verb.id, title: verb.title, description: description, problems: problems,
                                 effect: verb.effect(params)))
        }
        return TestReport(trigger: trigger, conditions: conditions,
                          conditionsHold: conditions.allSatisfy(\.holds), actions: actions,
                          needsTrust: requiresTrust(rule) && rule.confirm == .none && !isTrusted(rule))
    }

    /// What `{trigger.value}` stands for in Test run and Run now: the trigger leaf's current
    /// reading, or "manual".
    func manualTriggerValue(for rule: Rule) -> String {
        guard let kind = TriggerCatalog.kind(rule.trigger.type), kind.mode == .predicate,
              let leaf = kind.leaves.first else { return "manual" }
        return leafText(leaf) ?? "manual"
    }

    // MARK: Run now

    /// Really runs the rule, with the usual confirmations: an untrusted destructive or outward
    /// rule, and any "ask every time" rule, asks in an alert first. Conditions and limits are
    /// not applied (the user asked); the run is logged as "manual".
    public func runNow(_ ruleID: String) async {
        guard isRunning, let rule = rule(ruleID) else { return }
        let needsAsk = rule.confirm == .askEveryTime || (requiresTrust(rule) && !isTrusted(rule))
        if needsAsk {
            let sheet = await trustSheet(for: rule)
            let worst = sheet.actions.compactMap(\.effect).max() ?? .benign
            let approved = await context.confirm.confirm(ConfirmationRequest(
                title: "Run \"\(rule.name)\" now?",
                message: "This rule does the following once, now.",
                detail: sheet.plainText, confirmTitle: "Run",
                style: worst == .destructive ? .destructive : (worst == .outward ? .outward : .normal)))
            guard approved else {
                record(rule, trigger: "manual", result: .declined, detail: "declined by the user")
                return
            }
        }
        await execute(rule, trigger: manualTriggerValue(for: rule), chain: [rule.id], manual: true)
    }

    // MARK: Trust sheet

    /// Everything the rule would do, in full: trigger, conditions, every action with its resolved
    /// parameters, and the first lines of any script.
    public func trustSheet(for rule: Rule) async -> TrustSheet {
        let resolver = templateResolver(trigger: manualTriggerValue(for: rule))
        var actions: [TrustSheet.ActionLine] = []
        var previews: [TrustSheet.ScriptPreview] = []
        for action in rule.actions {
            let resolved = resolver.resolve(action.params)
            let parameters = action.params.keys.sorted().map { key -> String in
                let raw = Self.display(action.params[key])
                let final = Self.display(resolved[key])
                return raw == final ? "\(key): \(raw)" : "\(key): \(raw)  =>  \(final)"
            }
            if let verb = verb(for: action.verb) {
                let problems = verb.validate(resolved)
                actions.append(.init(title: verb.title, effect: verb.effect(action.params),
                                     description: problems.isEmpty ? await verb.describe(resolved) : "Cannot run: " + problems.joined(separator: "; "),
                                     parameters: parameters))
            } else {
                actions.append(.init(title: action.verb, effect: nil, description: "Not available: its feature is off", parameters: parameters))
            }
            if action.verb == "launcher.runScript" {
                if let url = scriptFile(of: action) {
                    previews.append(.init(path: url.path, firstLines: scripts.firstLines(url) ?? "(cannot read the file)"))
                } else if case .text(let name)? = action.params["script"] {
                    previews.append(.init(path: name, firstLines: "(no script command with this name)"))
                }
            }
        }
        return TrustSheet(ruleName: rule.name, trigger: triggerWords(rule),
                          conditions: rule.conditions.map(ConditionEvaluator.words), actions: actions, scripts: previews)
    }

    static func display(_ value: VerbValue?) -> String {
        switch value {
        case .text(let v), .choice(let v): v
        case .number(let v): Scalar.number(v).text
        case .flag(let v): v ? "yes" : "no"
        case .app(let v): v
        case .file(let v): v.path
        case .url(let v): v.absoluteString
        case .duration(let v): "\(Scalar.number(v).text) s"
        case nil: ""
        }
    }
}
