import Foundation
import QalmCore

/// What one call would need a grant for (PRD 8.2): its class, its targets and the values the
/// constraints read. Built by the engine from the tool's input; pure data.
public struct GrantRequest: Sendable, Equatable {
    public var actionClass: ActionClass
    /// Bundle IDs the call acts on.
    public var apps: [String]
    /// Hosts the call reaches (lowercased).
    public var sites: [String]
    /// Files and folders the call names.
    public var paths: [URL]
    public var shortcut: String?
    public var mcpTool: (server: String, tool: String)? {
        get { mcpServer.flatMap { s in mcpToolName.map { (s, $0) } } }
        set { mcpServer = newValue?.server; mcpToolName = newValue?.tool }
    }
    var mcpServer: String?
    var mcpToolName: String?
    /// Every recipient (email address or handle), lowercased.
    public var recipients: [String]
    /// File names of attachments.
    public var attachments: [String]
    /// Items the call acts on (files trashed, files edited); 1 for a single action.
    public var itemCount: Int
    /// Per path: days since it was last modified; nil when unknown.
    public var ageDays: [Double?]
    /// The call replies to the original sender of the message it answers (set by a reply tool).
    public var replyToSender: Bool

    public init(actionClass: ActionClass, apps: [String] = [], sites: [String] = [], paths: [URL] = [],
                shortcut: String? = nil, recipients: [String] = [], attachments: [String] = [], itemCount: Int = 1,
                ageDays: [Double?] = [], replyToSender: Bool = false) {
        self.actionClass = actionClass
        self.apps = apps
        self.sites = sites.map { $0.lowercased() }
        self.paths = paths
        self.shortcut = shortcut
        self.recipients = recipients.map { $0.lowercased() }
        self.attachments = attachments
        self.itemCount = itemCount
        self.ageDays = ageDays
        self.replyToSender = replyToSender
    }

    public static func == (a: GrantRequest, b: GrantRequest) -> Bool {
        a.actionClass == b.actionClass && a.apps == b.apps && a.sites == b.sites && a.paths == b.paths
            && a.shortcut == b.shortcut && a.mcpServer == b.mcpServer && a.mcpToolName == b.mcpToolName
            && a.recipients == b.recipients && a.attachments == b.attachments && a.itemCount == b.itemCount
            && a.ageDays == b.ageDays && a.replyToSender == b.replyToSender
    }
}

/// What the task knows that decides whether a grant may be used (PRD 8.2 "When a grant does not apply").
public struct GrantContext: Sendable {
    public var autonomy: AutonomyLevel
    /// Values in the call's input that came from untrusted content rather than the user, as
    /// `TaintTracker.flagged(in:)` lists them ("bob@evil.test (from mail_find)").
    public var taintedValues: [String]
    /// The injection scanner had a confirmed hit in this task.
    public var injectionConfirmed: Bool
    /// How the task came in (a chat hand-off or a dropped file is not the user's words).
    public var entry: AutopilotSubmission.Entry
    /// The call combines untrusted input, private data and a change (rule of two, PRD 8.5).
    public var ruleOfTwo: Bool
    /// An argument of the call carries an untrusted label (PRD 8.5), even when the rule of two
    /// does not hold: a destructive change shaped by it never runs under a grant.
    public var untrustedInfluence: Bool
    /// Per grant id: items already done under it in this task (`maxPerRun`).
    public var itemsThisTask: [String: Int]
    /// Per grant id: uses in the last 24 hours (`maxPerDay`).
    public var usesToday: @Sendable (String) -> Int
    /// True when an address is in the user's contacts or a confirmed named place.
    public var isContact: @Sendable (String) -> Bool
    public var now: Date

    public init(autonomy: AutonomyLevel, taintedValues: [String] = [], injectionConfirmed: Bool = false,
                entry: AutopilotSubmission.Entry = .commandBar, ruleOfTwo: Bool = false, untrustedInfluence: Bool = false,
                itemsThisTask: [String: Int] = [:],
                usesToday: @escaping @Sendable (String) -> Int = { _ in 0 },
                isContact: @escaping @Sendable (String) -> Bool = { _ in false }, now: Date = Date()) {
        self.autonomy = autonomy
        self.taintedValues = taintedValues
        self.injectionConfirmed = injectionConfirmed
        self.entry = entry
        self.ruleOfTwo = ruleOfTwo
        self.untrustedInfluence = untrustedInfluence
        self.itemsThisTask = itemsThisTask
        self.usesToday = usesToday
        self.isContact = isContact
        self.now = now
    }
}

/// One "when a grant does not apply" condition (PRD 8.2 items 1, 2, 3 and 5; item 4, the
/// constraints, is `GrantMatcher.violation`). A veto returns why the grant is skipped, or nil.
public protocol GrantVeto: Sendable {
    var name: String { get }
    func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String?
}

/// Item 1: an outward parameter (recipient, URL, upload path, form value) came from untrusted
/// content. A value the grant itself lists (an address, a domain) is trusted by construction.
public struct TaintedParameterVeto: GrantVeto {
    public init() {}
    public var name: String { "tainted" }
    public func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? {
        let listed = Set((grant.constraints.recipients ?? []).map { $0.lowercased() })
        let domains = (grant.constraints.recipientDomains ?? []).map { $0.lowercased() }
        let tainted = context.taintedValues.filter { line in
            let value = line.components(separatedBy: " (from ").first?.lowercased() ?? line.lowercased()
            if listed.contains(value) { return false }
            // The user's contacts are a trusted store (PRD 8.2 item 1, 8.4).
            if value.contains("@"), context.isContact(value) { return false }
            if value.contains("@"), let domain = value.split(separator: "@").last.map(String.init),
               domains.contains(where: { domain == $0 }) { return false }
            return true
        }
        guard !tainted.isEmpty else { return nil }
        return "a value came from content a background task read, not from you: \(tainted.joined(separator: ", "))"
    }
}

/// Item 3: a confirmed injection hit disables grants for the rest of the task.
public struct InjectionHitVeto: GrantVeto {
    public init() {}
    public var name: String { "injection" }
    public func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? {
        context.injectionConfirmed ? "this task read content with instructions aimed at an AI" : nil
    }
}

/// Item 5: a task started by the chat hand-off or a dropped file may act on content the user has
/// not seen, so its grants do not apply.
public struct UnseenContentVeto: GrantVeto {
    public init() {}
    public var name: String { "unseen" }
    public func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? {
        switch context.entry {
        case .chat: "the task came from a chat hand-off, so it may act on content you have not seen"
        case .drop: "the task came from a dropped file, so it may act on content you have not seen"
        default: nil
        }
    }
}

/// Item 2: the rule of two (PRD 8.5), computed per call by the engine from the argument labels
/// (`RuleOfTwo`). The one exception: a grant limited to "reply to the original sender only",
/// where the recipient is trusted by construction. Untrusted influence on a destructive change
/// vetoes every grant, rule of two or not ("untrusted input plus state change is not safe").
public struct RuleOfTwoVeto: GrantVeto {
    public init() {}
    public var name: String { "ruleOfTwo" }
    public func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? {
        if context.untrustedInfluence, ActionClassEffects.minimumEffect(for: request.actionClass) == .destructive {
            return "this change was shaped by content a background task read, so it asks first"
        }
        guard context.ruleOfTwo else { return nil }
        if grant.constraints.rule == .replyToSender, request.replyToSender { return nil }
        return "this task holds untrusted content, private data and the power to send, so every outward action asks"
    }
}

/// What the grant check decided for one call.
public enum GrantDecision: Sendable, Equatable {
    /// No grant covers the class and target.
    case none
    /// This grant covers the call; it runs without asking.
    case use(AutonomyGrant)
    /// Grants matched but each was skipped; the reasons, one per grant.
    case skipped([String])

    public var grant: AutonomyGrant? { if case .use(let g) = self { g } else { nil } }
}

/// Finds the grant that covers a call (PRD 8.2). Pure: every rule is unit-tested.
public enum GrantMatcher {
    public static let defaultVetoes: [any GrantVeto] = [TaintedParameterVeto(), InjectionHitVeto(), RuleOfTwoVeto(), UnseenContentVeto()]

    public static func decide(_ request: GrantRequest, grants: [AutonomyGrant], context: GrantContext,
                              vetoes: [any GrantVeto] = defaultVetoes) -> GrantDecision {
        // A grant auto-approves only at level 3, and never for a class that is not grantable.
        guard context.autonomy == .useGrants, request.actionClass.isGrantable else { return .none }
        var reasons: [String] = []
        for grant in grants where grant.actionClass == request.actionClass && covers(grant.target, request) {
            if grant.isExpired(at: context.now) {
                reasons.append("the grant \u{201C}\(grant.summary())\u{201D} has expired")
                continue
            }
            if let why = violation(request, grant: grant, context: context) {
                reasons.append(why)
                continue
            }
            if let why = vetoes.lazy.compactMap({ $0.veto(request, grant: grant, context: context) }).first {
                reasons.append(why)
                continue
            }
            return .use(grant)
        }
        return reasons.isEmpty ? .none : .skipped(reasons)
    }

    /// True when the grant's target covers every target the call names.
    public static func covers(_ target: AutonomyGrant.Target, _ request: GrantRequest) -> Bool {
        switch target {
        case .app(let id):
            return request.apps.contains(id)
        case .site(let domain):
            let d = domain.lowercased()
            return !request.sites.isEmpty && request.sites.allSatisfy { $0 == d || $0.hasSuffix("." + d) }
        case .folder(let folder):
            return !request.paths.isEmpty && request.paths.allSatisfy { PolicyGate.isInside($0, folder) }
        case .shortcut(let name):
            return request.shortcut.map { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ?? false
        case .mcpTool(let server, let tool):
            return request.mcpServer == server && request.mcpToolName == tool
        }
    }

    /// Item 4: the first constraint the call exceeds, in words; nil when it fits.
    public static func violation(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? {
        let c = grant.constraints
        if let max = c.maxPerDay, context.usesToday(grant.id) >= max {
            return "the grant allows \(max) a day and that many have run"
        }
        if let max = c.maxPerRun, (context.itemsThisTask[grant.id] ?? 0) + request.itemCount > max {
            return "the grant allows \(max) item\(max == 1 ? "" : "s") per task"
        }
        if !c.fileTypes.isEmpty {
            let types = Set(c.fileTypes)
            if let odd = request.paths.first(where: { !types.contains($0.pathExtension.lowercased()) }) {
                return "\(odd.lastPathComponent) is not one of the file types the grant allows (\(c.fileTypes.joined(separator: ", ")))"
            }
        }
        if let days = c.olderThanDays {
            if request.ageDays.count != request.paths.count || request.ageDays.contains(where: { ($0 ?? -1) < Double(days) }) {
                return "an item was changed less than \(days) day\(days == 1 ? "" : "s") ago (or its age is unknown)"
            }
        }
        if !request.attachments.isEmpty {
            let allowed = Set((c.attachments ?? []).map { ($0 as NSString).lastPathComponent.lowercased() })
            if let odd = request.attachments.first(where: { !allowed.contains(($0 as NSString).lastPathComponent.lowercased()) }) {
                return "the grant does not list the attachment \((odd as NSString).lastPathComponent)"
            }
        }
        if let folders = c.sourceFolders, !folders.isEmpty {
            if let odd = request.paths.first(where: { p in !folders.contains { PolicyGate.isInside(p, $0) } }) {
                return "\(odd.lastPathComponent) is outside the folders the grant shares from"
            }
        }
        if let rule = c.rule {
            if request.recipients.isEmpty, rule != .replyToSender { return "the call names no recipient the grant can check" }
            switch rule {
            case .addresses:
                let listed = Set((c.recipients ?? []).map { $0.lowercased() })
                if let odd = request.recipients.first(where: { !listed.contains($0) }) { return "\(odd) is not on the grant's list" }
            case .domains:
                let domains = Set((c.recipientDomains ?? []).map { $0.lowercased() })
                if let odd = request.recipients.first(where: { r in
                    guard let d = r.split(separator: "@").last.map(String.init), r.contains("@") else { return true }
                    return !domains.contains(d)
                }) { return "\(odd) is not at a domain the grant allows" }
            case .contacts:
                if let odd = request.recipients.first(where: { !context.isContact($0) }) { return "\(odd) is not in your contacts" }
            case .replyToSender:
                if !request.replyToSender { return "the grant covers replies to the original sender only" }
            }
        }
        return nil
    }
}

/// The narrowest grant that would have covered a call (PRD 8.2 "Always allow…"): its exact
/// class and one target, recipients listed by address, no attachments, a per-day cap for sends,
/// the items' folder and types for the Trash. The user widens it deliberately in the sheet.
public enum GrantSuggester {
    public static func narrowest(_ request: GrantRequest, origin: String, now: Date = Date()) -> AutonomyGrant? {
        let cls = request.actionClass
        guard cls.isGrantable else { return nil }
        let kinds = cls.grantTargetKinds
        var target: AutonomyGrant.Target?
        if kinds.contains(.shortcut), let name = request.shortcut { target = .shortcut(name) }
        else if kinds.contains(.mcpTool), let server = request.mcpServer, let tool = request.mcpToolName { target = .mcpTool(server: server, tool: tool) }
        else if kinds.contains(.site), let site = request.sites.first, Set(request.sites).count == 1 { target = .site(site) }
        else if kinds.contains(.folder), let folder = commonFolder(request.paths) { target = .folder(folder) }
        else if kinds.contains(.app), let app = request.apps.first { target = .app(app) }
        guard let target else { return nil }

        var c = AutonomyGrant.Constraints()
        if !request.recipients.isEmpty {
            c.recipientRule = request.replyToSender ? AutonomyGrant.RecipientRule.replyToSender.rawValue : AutonomyGrant.RecipientRule.addresses.rawValue
            if !request.replyToSender { c.recipients = Array(NSOrderedSet(array: request.recipients)) as? [String] }
        }
        if !request.attachments.isEmpty { c.attachments = request.attachments.map { ($0 as NSString).lastPathComponent } }
        switch cls {
        case .sendEmail, .sendMessage, .submitForm, .postPublic: c.maxPerDay = 10
        case .deleteTrash:
            let types = Set(request.paths.map { $0.pathExtension.lowercased() }.filter { !$0.isEmpty })
            if !types.isEmpty, types.count <= 3 { c.fileFilter = types.sorted().joined(separator: ", ") }
            c.maxPerRun = max(request.itemCount, 10)
        default: break
        }
        let grant = AutonomyGrant(actionClass: cls, target: target, constraints: c, createdAt: now, origin: origin)
        return GrantStore.validate(grant) == nil ? grant : nil
    }

    /// The deepest folder holding every path (a file's own folder for one file).
    static func commonFolder(_ paths: [URL]) -> URL? {
        let folders = paths.map { $0.standardizedFileURL.deletingLastPathComponent().pathComponents }
        guard var common = folders.first, !common.isEmpty else { return nil }
        for parts in folders.dropFirst() {
            var n = 0
            while n < min(common.count, parts.count), common[n] == parts[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        guard common.count > 1 else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: common), isDirectory: true)
    }
}
