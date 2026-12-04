import Foundation
import QalmCore

/// What the engine does with one tool call (10A.5 effect classes, scope lock, app access).
public enum PolicyVerdict: Sendable, Equatable {
    /// Runs without asking.
    case allow
    /// Asks every time, showing exactly what will happen (destructive, outward, settings).
    case confirm(String)
    /// Never runs; the agent hands over to the user (blocked class).
    case handover(String)
    /// Never runs, whatever the user says (deny app, qalm itself, a path outside the roots,
    /// Mail's Send). The user sees the reason.
    case refuse(String)
    /// Outside the approved plan: "Allow once" or "Stop".
    case outOfScope(String)
    /// An unlisted app on first use: the user picks read, act or deny.
    case askAccess(bundleID: String)
}

/// Everything the gate needs about one call.
public struct PolicyCall: Sendable {
    public var toolName: String
    public var input: JSON
    public var effect: ToolEffect
    /// Bundle IDs the call touches.
    public var apps: [String]
    /// File URLs the call names.
    public var paths: [URL]
    /// The access the call needs on each app.
    public var requiredAccess: AutopilotAppAccessLevel
    /// A hard refusal found earlier (the AX classifier's Send rule).
    public var refusal: String?
    /// The call's action class (PRD 8.2), when the engine settled one.
    public var actionClass: ActionClass?

    public init(toolName: String, input: JSON, effect: ToolEffect, apps: [String], paths: [URL],
                requiredAccess: AutopilotAppAccessLevel, refusal: String? = nil, actionClass: ActionClass? = nil) {
        self.actionClass = actionClass
        self.toolName = toolName
        self.input = input
        self.effect = effect
        self.apps = apps
        self.paths = paths
        self.requiredAccess = requiredAccess
        self.refusal = refusal
    }
}

/// What the v3 gate decided for one call: the verdict, and the grant that turned a confirmation
/// into `allow` (PRD 8.2), or why matching grants were skipped.
public struct PolicyDecision: Sendable, Equatable {
    public var verdict: PolicyVerdict
    public var grant: AutonomyGrant?
    public var grantSkipped: [String]

    public init(verdict: PolicyVerdict, grant: AutonomyGrant? = nil, grantSkipped: [String] = []) {
        self.verdict = verdict
        self.grant = grant
        self.grantSkipped = grantSkipped
    }
}

/// The policy table. Pure, so every rule is unit-tested (10A.7 item 4).
public enum PolicyGate {
    /// What a level 0 task says when a changing call reaches the gate outside a dry run (the
    /// engine runs level 0 tasks as dry runs, PRD 8.10, so this is a backstop).
    public static let suggestRefusal = "This task runs at level 0, Suggest: a background task plans, reads and previews what would happen, but changes nothing. To let it act, choose another level on the plan card or in Settings > Background tasks > Autonomy."

    /// PolicyGate v3 (PRD 8.1, 8.2): the v2 table, then the autonomy level, then grants.
    ///
    /// - Level 0 refuses every changing call (reads run).
    /// - Level 1 asks before every changing call.
    /// - Level 2 is the v2 table.
    /// - Level 3 lets a grant turn a confirmation (and only a confirmation: never a refusal,
    ///   a hand-off, an out-of-scope step or a first-use access question) into `allow`, when the
    ///   class is grantable and no "when a grant does not apply" condition holds.
    public static func decide(_ call: PolicyCall, scope: AutopilotScope, access: AppAccessPolicy, autonomy: AutonomyLevel,
                              request: GrantRequest? = nil, grants: [AutonomyGrant] = [], context: GrantContext? = nil,
                              vetoes: [any GrantVeto] = GrantMatcher.defaultVetoes, ruleOfTwo: RuleOfTwo? = nil,
                              appName: (String) -> String = { $0 }) -> PolicyDecision {
        let decision = grantDecision(call, scope: scope, access: access, autonomy: autonomy, request: request, grants: grants,
                                     context: context, vetoes: vetoes, appName: appName)
        return enforce(ruleOfTwo, on: decision, call: call, request: request)
    }

    /// The rule of two at the gate (PRD 8.5): a call that would run without asking but combines
    /// untrusted influence, private data and an outward effect (or untrusted influence and a
    /// destructive one) asks instead, showing why. A "reply to the original sender only" grant
    /// is the one exception for outward calls.
    public static func enforce(_ rule: RuleOfTwo?, on decision: PolicyDecision, call: PolicyCall,
                               request: GrantRequest?) -> PolicyDecision {
        guard let rule, let why = rule.reason(effect: call.effect) else { return decision }
        switch decision.verdict {
        case .allow:
            if let grant = decision.grant, call.effect != .destructive, grant.constraints.rule == .replyToSender,
               request?.replyToSender == true {
                return decision
            }
            return PolicyDecision(verdict: .confirm(why),
                                  grantSkipped: decision.grant.map { _ in ["the rule of two applies to this call"] } ?? decision.grantSkipped)
        case .confirm(let reason):
            return PolicyDecision(verdict: .confirm("\(reason) \(why)"), grant: nil, grantSkipped: decision.grantSkipped)
        default:
            return decision
        }
    }

    static func grantDecision(_ call: PolicyCall, scope: AutopilotScope, access: AppAccessPolicy, autonomy: AutonomyLevel,
                              request: GrantRequest?, grants: [AutonomyGrant], context: GrantContext?,
                              vetoes: [any GrantVeto], appName: (String) -> String) -> PolicyDecision {
        let verdict = evaluate(call, scope: scope, access: access, autonomy: autonomy, appName: appName)
        guard case .confirm = verdict, autonomy == .useGrants, let request, let context,
              call.effect != .blocked, request.actionClass.isGrantable else {
            return PolicyDecision(verdict: verdict)
        }
        switch GrantMatcher.decide(request, grants: grants, context: context, vetoes: vetoes) {
        case .use(let grant): return PolicyDecision(verdict: .allow, grant: grant)
        case .skipped(let why): return PolicyDecision(verdict: verdict, grantSkipped: why)
        case .none: return PolicyDecision(verdict: verdict)
        }
    }

    /// The v2 table adjusted for the autonomy level (no grants).
    public static func evaluate(_ call: PolicyCall, scope: AutopilotScope, access: AppAccessPolicy, autonomy: AutonomyLevel,
                                appName: (String) -> String = { $0 }) -> PolicyVerdict {
        let verdict = evaluate(call, scope: scope, access: access, appName: appName)
        let changing = call.effect >= .localReversible
        switch autonomy {
        case .suggest:
            if changing, case .refuse = verdict { return verdict }
            return changing ? .refuse(suggestRefusal) : verdict
        case .confirmEach:
            if changing, verdict == .allow { return .confirm("You asked to confirm each change (level 1).") }
            return verdict
        case .confirmOutward, .useGrants:
            return verdict
        }
    }

    public static func evaluate(_ call: PolicyCall, scope: AutopilotScope, access: AppAccessPolicy,
                                appName: (String) -> String = { $0 }) -> PolicyVerdict {
        if let refusal = call.refusal { return .refuse(refusal) }

        // Hard rules first: qalm itself, denied apps, too little access, paths outside the roots.
        for app in call.apps {
            let decision = access.decision(for: app)
            switch decision.source {
            case .ownApp:
                return .refuse("A background task never acts on qalm's own windows.")
            case .defaultDeny(let why):
                return .refuse("\(appName(app)) is \(why). A background task never uses it; you can change that only in Settings.")
            default:
                break
            }
            guard let level = decision.level else { return .askAccess(bundleID: app) }
            if level == .deny {
                return .refuse("You set \(appName(app)) to Deny in Background tasks settings.")
            }
            if level < call.requiredAccess {
                return .refuse("\(appName(app)) is set to \u{201C}\(level.rawValue)\u{201D}; this step needs \u{201C}\(call.requiredAccess.rawValue)\u{201D}.")
            }
        }
        for path in call.paths where !scope.allows(path) {
            return .refuse("\(abbreviate(path)) is outside the folders a background task may use (\(scope.allowedRoots.map(abbreviate).joined(separator: ", "))).")
        }

        if call.effect == .blocked {
            return .handover("This needs you: \(call.toolName) is something a background task never does (purchases, payments, signing in, accepting terms, installing, entering credentials).")
        }

        // Scope lock: apps, folders and the effect ceiling the plan fixed.
        for app in call.apps where !scope.apps.contains(app) {
            return .outOfScope("A background task wants to use \(appName(app)), which was not in the plan.")
        }
        if !scope.folders.isEmpty {
            for path in call.paths where !scope.folders.contains(where: { isInside(path, $0) }) {
                return .outOfScope("A background task wants to use \(abbreviate(path)), which is outside the folders in the plan.")
            }
        }
        if call.effect > scope.maxEffect {
            return .outOfScope("This step is \(describe(call.effect)), more than the plan approved (\(describe(scope.maxEffect))).")
        }

        if call.effect.needsConfirmation {
            return .confirm("This step is \(describe(call.effect)).")
        }
        return .allow
    }

    public static func describe(_ effect: ToolEffect) -> String {
        switch effect {
        case .read: "read-only"
        case .localReversible: "a reversible local change"
        case .destructive: "destructive"
        case .outward: "outward (it sends, shares or runs something)"
        case .settings: "a settings change"
        case .blocked: "blocked"
        }
    }

    static func isInside(_ path: URL, _ folder: URL) -> Bool {
        let p = path.standardizedFileURL.resolvingSymlinksInPath().path
        let f = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return p == f || p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }

    static func abbreviate(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Works out which apps and paths a call touches and what access it needs, from the tool name
/// and its input. Tools from QalmAutopilotTools meet the engine only through Core, so this is
/// by naming convention: the 10A.3 tool prefixes and the input keys below.
public struct CallInspector: Sendable {
    /// Tool-name prefixes of the 10A.3 tier 1 tools and the app each drives.
    public static let prefixApps: [(String, String)] = [
        ("mail_", "com.apple.mail"), ("notes_", "com.apple.Notes"), ("safari_", "com.apple.Safari"),
        ("calendar_", "com.apple.iCal"), ("reminders_", "com.apple.reminders"), ("finder_", "com.apple.finder"),
        ("contacts_", "com.apple.AddressBook"),
    ]
    /// Input keys that name an app.
    static let appKeys: Set<String> = ["app", "bundle_id", "bundleID", "application", "player"]
    /// Input keys that name files or folders.
    static let pathKeys: Set<String> = ["path", "paths", "file", "files", "folder", "source", "sources",
                                        "destination", "from", "to", "target", "output", "directory", "attachments",
                                        "parent", "root", "items", "zip_path"]
    /// Tools that only open things.
    static let launchTools: Set<String> = ["apps_open", "documents_open", "urls_open"]

    /// Resolves an app name or bundle ID to a bundle ID; nil when unknown.
    public var resolveApp: @Sendable (String) -> String?

    public init(resolveApp: @escaping @Sendable (String) -> String? = CallInspector.liveResolveApp) {
        self.resolveApp = resolveApp
    }

    public func apps(toolName: String, input: JSON) -> [String] {
        var out: [String] = []
        if let (_, app) = Self.prefixApps.first(where: { toolName.hasPrefix($0.0) }) { out.append(app) }
        if toolName.hasPrefix("music_") {
            let player = input["player"]?.stringValue ?? input["app"]?.stringValue
            out.append(player.flatMap(resolveApp) ?? "com.apple.Music")
        }
        for (key, value) in input.objectValue ?? [:] where Self.appKeys.contains(key) {
            for s in TaintTracker.strings(in: value) {
                let id = resolveApp(s) ?? s
                if !out.contains(id) { out.append(id) }
            }
        }
        return out
    }

    public func paths(input: JSON) -> [URL] {
        var out: [URL] = []
        for (key, value) in input.objectValue ?? [:] {
            let strings = TaintTracker.strings(in: value)
            for s in strings {
                if s.contains("://") && !s.hasPrefix("file://") { continue }
                let looksLikePath = s.hasPrefix("/") || s.hasPrefix("~/") || s.hasPrefix("file://")
                guard looksLikePath || (Self.pathKeys.contains(key) && s.contains("/")) else { continue }
                let url: URL
                if s.hasPrefix("file://"), let u = URL(string: s) { url = u }
                else { url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath) }
                out.append(url.standardizedFileURL)
            }
        }
        return out
    }

    public func requiredAccess(toolName: String, effect: ToolEffect) -> AutopilotAppAccessLevel {
        if Self.launchTools.contains(toolName) { return .launch }
        return effect == .read ? .read : .act
    }

    /// Bundle IDs pass through; names are matched against running apps, then Launch Services.
    public static let liveResolveApp: @Sendable (String) -> String? = { name in
        if name.contains("."), !name.contains(" "), !name.hasSuffix(".app") { return name }
        return LiveAppLookup.bundleID(forName: name)
    }
}
