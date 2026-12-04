import Foundation

// Autopilot contract revision r3, additive types (Autopilot v3 PRD 12.1). The breaking enum
// cases and the new members of existing types are in AutopilotTypes.swift and AutopilotModel.swift.
// Recorded in docs/V2-SPEC.md "v3 Core contract changes (Autopilot r3)".

/// The surface a tool or step acts on (PRD 5.1).
public enum ToolSurface: String, Sendable, Codable, CaseIterable {
    case native, ax, web, vision, system, isolated
}

/// The finer class grants attach to (PRD 8.2): "send.email", "submit.form", "delete.trash".
public struct ActionClass: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// Whether a call can be repeated safely (PRD 5.1, 4.9 resume rule 3).
public enum ToolIdempotency: String, Sendable, Codable {
    /// Running it twice is the same as once (creating a folder, setting a value).
    case idempotent
    /// State shows whether it landed, so a retry can check first.
    case checkable
    /// Never retried blind (an outward send).
    case nonIdempotent
}

/// The post-condition vocabulary (PRD 6.1): checks the engine evaluates without a model, plus
/// `judged`, the only kind that calls the verifier.
public indirect enum Postcondition: Sendable, Equatable, Codable {
    case fileExists(path: String, minSize: Int?, sha256: String?)
    case fileAbsent(path: String)
    case folderContains(path: String, count: Int)
    case eventExists(identifier: String?, title: String?, start: Date?)
    case reminderExists(identifier: String?, title: String?)
    case noteContains(identifier: String, text: String)
    case mailDraftExists(recipients: [String], subjectContains: String?, bodyHash: String?)
    case mailInSent(messageID: String)
    case axValue(app: String, selector: String, equals: String)
    case axExists(app: String, selector: String)
    case domExists(selector: String?, text: String?)
    case urlMatches(pattern: String)
    case blackboardHas(key: String)
    case verbResult(verb: String)
    case judged(rubric: String)
    case all([Postcondition])
    case any([Postcondition])

    /// The kind's name, as tools list it in `supportedPostconditions` and evaluators in `kinds`.
    public var kind: String {
        switch self {
        case .fileExists: "fileExists"
        case .fileAbsent: "fileAbsent"
        case .folderContains: "folderContains"
        case .eventExists: "eventExists"
        case .reminderExists: "reminderExists"
        case .noteContains: "noteContains"
        case .mailDraftExists: "mailDraftExists"
        case .mailInSent: "mailInSent"
        case .axValue: "axValue"
        case .axExists: "axExists"
        case .domExists: "domExists"
        case .urlMatches: "urlMatches"
        case .blackboardHas: "blackboardHas"
        case .verbResult: "verbResult"
        case .judged: "judged"
        case .all: "all"
        case .any: "any"
        }
    }

    /// True when evaluating it needs no model call anywhere in the tree.
    public var isDeterministic: Bool {
        switch self {
        case .judged: false
        case .all(let parts), .any(let parts): parts.allSatisfy(\.isDeterministic)
        default: true
        }
    }

    /// Every kind name the tree uses.
    public var kinds: Set<String> {
        switch self {
        case .all(let parts), .any(let parts): parts.reduce(into: [kind]) { $0.formUnion($1.kinds) }
        default: [kind]
        }
    }
}

/// What evaluating one post-condition found.
public enum PostconditionResult: Sendable, Equatable {
    /// The state was read and matches.
    case holds(String)
    /// The state was read and does not match.
    case fails(String)
    /// The state could not be read (no evaluator, a lookup error); the verifier decides.
    case unknown(String)

    public var evidence: String {
        switch self {
        case .holds(let s), .fails(let s), .unknown(let s): s
        }
    }
}

/// Evaluates post-condition kinds the engine cannot read itself. A tools target registers these
/// through `AutopilotToolRegistering.registerEvaluator` (an EventKit store, Mail). An evaluator
/// never throws and must return `.unknown` rather than guess.
public protocol PostconditionEvaluating: Sendable {
    var kinds: Set<String> { get }
    func evaluate(_ condition: Postcondition) async -> PostconditionResult
}

/// The user's contacts as a trusted store (PRD 8.4, 8.5). An address in it is not tainted even
/// when Autopilot also read it in an email; a name the user typed resolves to its addresses.
/// Returns nothing when contacts access is off. Never throws.
public protocol TrustedDirectory: Sendable {
    /// Addresses of the contacts whose name matches `name` (every word of it), lowercased.
    func addresses(named name: String) async -> [String]
    /// True when `address` belongs to a contact.
    func isContact(_ address: String) async -> Bool
}

/// What a hand-off asks the user to do themselves (PRD 5.2 `handoff`, 8.6).
public enum HandoffKind: String, Sendable, Codable, CaseIterable {
    case signIn, twoFactor, captcha, payment, systemDialog, terms, manual

    /// The card's prompt. `target` names the app or site.
    public func prompt(target: String?) -> String {
        let t = (target?.isEmpty == false) ? target! : nil
        switch self {
        case .signIn: return "Sign in to \(t ?? "the app") yourself, then press Continue. A background task never types passwords."
        case .twoFactor: return "Enter the verification code in \(t ?? "the app") yourself, then press Continue. A background task never reads or types codes."
        case .captcha: return "\(t ?? "The page") is checking for a person. Answer the challenge yourself, then press Continue."
        case .payment: return "Payment is yours to do: enter the details or press the final button in \(t ?? "the app") yourself, then press Continue."
        case .systemDialog: return "macOS is asking for permission. That is yours to answer. Press Continue when it is done."
        case .terms: return "Accepting terms is yours to decide in \(t ?? "the app"). Press Continue when it is done."
        case .manual: return "This step needs you\(t.map { " in \($0)" } ?? ""). Do it yourself, then press Continue."
        }
    }
}

/// One provenance label on a value (PRD 8.5).
public struct TaintLabel: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case user, trusted, privateData, untrusted }
    public var kind: Kind
    public var source: String?

    public init(kind: Kind, source: String? = nil) {
        self.kind = kind
        self.source = source
    }
}

/// What plan pinning freezes (PRD 8.4).
public struct PlanCommitments: Sendable, Equatable, Codable {
    public var actionClasses: Set<ActionClass>
    public var recipients: [String]
    public var recipientRule: String?
    /// Registrable domains.
    public var sites: Set<String>
    public var folders: [URL]
    public var maxOutwardActions: Int

    public init(actionClasses: Set<ActionClass> = [], recipients: [String] = [], recipientRule: String? = nil,
                sites: Set<String> = [], folders: [URL] = [], maxOutwardActions: Int = 0) {
        self.actionClasses = actionClasses
        self.recipients = recipients
        self.recipientRule = recipientRule
        self.sites = sites
        self.folders = folders
        self.maxOutwardActions = maxOutwardActions
    }
}

/// How much a task may do without asking (PRD 8.1).
public enum AutonomyLevel: Int, Sendable, Codable, CaseIterable {
    case suggest, confirmEach, confirmOutward, useGrants

    /// The name in Settings and on the plan card.
    public var title: String {
        switch self {
        case .suggest: "Suggest"
        case .confirmEach: "Confirm each change"
        case .confirmOutward: "Confirm outward and irreversible"
        case .useGrants: "Use my grants"
        }
    }

    /// One sentence on what the level does.
    public var explanation: String {
        switch self {
        case .suggest: "Plans and reads only. Nothing on your Mac changes."
        case .confirmEach: "Reads run; every change asks first."
        case .confirmOutward: "Reads and reversible changes run; anything destructive, outward or a settings change asks with the exact details."
        case .useGrants: "As level 2, but an action one of your grants covers runs without asking."
        }
    }
}

// MARK: - Action classes (PRD 8.2)

public extension ActionClass {
    static let readLocal: ActionClass = "read.local"
    static let readWeb: ActionClass = "read.web"
    static let writeLocal: ActionClass = "write.local"
    static let writeOverwrite: ActionClass = "write.overwrite"
    static let deleteTrash: ActionClass = "delete.trash"
    static let sendEmail: ActionClass = "send.email"
    static let sendMessage: ActionClass = "send.message"
    static let calendarInvite: ActionClass = "calendar.invite"
    static let submitForm: ActionClass = "submit.form"
    static let shareFile: ActionClass = "share.file"
    static let postPublic: ActionClass = "post.public"
    static let settingsApp: ActionClass = "settings.app"
    static let runShortcut: ActionClass = "run.shortcut"
    static let clipboardWrite: ActionClass = "clipboard.write"
    static let networkFetch: ActionClass = "network.fetch"
    static let mcpCall: ActionClass = "mcp.call"
    static let memoryWrite: ActionClass = "memory.write"
    static let scheduleCreate: ActionClass = "schedule.create"
    static let purchaseCommit: ActionClass = "purchase.commit"
    static let secretEntry: ActionClass = "secret.entry"
    /// A destructive call no finer class describes (an AX "Delete"); never grantable.
    static let destructiveOther: ActionClass = "destructive.other"
    /// An outward call no finer class describes; never grantable.
    static let outwardOther: ActionClass = "outward.other"

    /// Whether a grant may cover the class (PRD 8.2 "Grantable" column).
    enum Grantability: String, Sendable, Codable {
        /// Runs without a grant at level 2 (reads, local reversible writes).
        case notNeeded
        case grantable
        /// No grant can ever cover it (purchases, secrets, schedules, memory, unknown classes).
        case never
    }

    /// Every class with a row in PRD 8.2, in table order.
    static let known: [ActionClass] = [
        .readLocal, .readWeb, .writeLocal, .writeOverwrite, .deleteTrash, .sendEmail, .sendMessage, .calendarInvite,
        .submitForm, .shareFile, .postPublic, .settingsApp, .runShortcut, .clipboardWrite, .networkFetch, .mcpCall,
        .memoryWrite, .scheduleCreate, .purchaseCommit, .secretEntry, .destructiveOther, .outwardOther,
    ]

    /// Fixed in code; an unknown class is never grantable.
    var grantability: Grantability {
        switch self {
        case .readLocal, .readWeb, .writeLocal: .notNeeded
        case .writeOverwrite, .deleteTrash, .sendEmail, .sendMessage, .calendarInvite, .submitForm, .shareFile,
             .postPublic, .settingsApp, .runShortcut, .clipboardWrite, .networkFetch, .mcpCall: .grantable
        default: .never
        }
    }

    var isGrantable: Bool { grantability == .grantable }

    /// The class in plain words, for grant rows and receipts ("Send email").
    var title: String {
        switch self {
        case .readLocal: "Read on this Mac"
        case .readWeb: "Read the web"
        case .writeLocal: "Create or move items"
        case .writeOverwrite: "Edit existing items"
        case .deleteTrash: "Move to the Trash"
        case .sendEmail: "Send email"
        case .sendMessage: "Send messages"
        case .calendarInvite: "Notify invitees"
        case .submitForm: "Submit forms"
        case .shareFile: "Share files"
        case .postPublic: "Post publicly"
        case .settingsApp: "Change app settings"
        case .runShortcut: "Run a shortcut"
        case .clipboardWrite: "Write the clipboard"
        case .networkFetch: "Send data to a site"
        case .mcpCall: "Use an MCP tool"
        case .memoryWrite: "Remember something"
        case .scheduleCreate: "Create a schedule"
        case .purchaseCommit: "Buy or book"
        case .secretEntry: "Enter a secret"
        case .destructiveOther: "Destructive action"
        case .outwardOther: "Outward action"
        default: rawValue
        }
    }

    /// The receipt verb for a call that ran under a grant ("Sent", "Moved to the Trash").
    var receiptVerb: String {
        switch self {
        case .sendEmail, .sendMessage: "Sent"
        case .deleteTrash: "Moved to the Trash"
        case .submitForm: "Submitted"
        case .shareFile: "Shared"
        case .postPublic: "Posted"
        case .runShortcut: "Ran"
        case .settingsApp: "Changed"
        case .writeOverwrite: "Edited"
        default: "Done"
        }
    }

    /// Which grant target kinds fit the class (PRD 8.2: per folder, per app, per site, per shortcut).
    var grantTargetKinds: Set<AutonomyGrant.Target.Kind> {
        switch self {
        case .writeOverwrite: [.folder, .app]
        case .deleteTrash: [.folder, .app]
        case .sendEmail, .sendMessage, .calendarInvite, .clipboardWrite: [.app]
        case .submitForm, .postPublic: [.site, .app]
        case .shareFile, .networkFetch: [.site]
        case .settingsApp: [.app]
        case .runShortcut: [.shortcut]
        case .mcpCall: [.mcpTool]
        default: []
        }
    }
}

/// A standing permission for one action class on one target (PRD 8.2), kept in `grants.json`
/// (`qalm.grants/1`). Only the user's clicks create, edit or revoke one; the model cannot.
public struct AutonomyGrant: Sendable, Equatable, Codable, Identifiable {
    public enum Target: Sendable, Equatable, Codable, Hashable {
        case app(String)
        case site(String)
        case folder(URL)
        case shortcut(String)
        case mcpTool(server: String, tool: String)

        public enum Kind: String, Sendable, Codable, CaseIterable { case app, site, folder, shortcut, mcpTool }

        public var kind: Kind {
            switch self {
            case .app: .app
            case .site: .site
            case .folder: .folder
            case .shortcut: .shortcut
            case .mcpTool: .mcpTool
            }
        }
    }

    /// How a send grant limits recipients (PRD 8.2).
    public enum RecipientRule: String, Sendable, Codable, CaseIterable {
        /// People in the user's contacts (or a confirmed named place).
        case contacts
        /// Exactly the listed addresses.
        case addresses
        /// Anyone at the listed domains.
        case domains
        /// Only the original sender of the message being replied to.
        case replyToSender
    }

    public struct Constraints: Sendable, Equatable, Codable {
        /// Who may receive: a `RecipientRule` raw value; nil means any recipient.
        public var recipientRule: String?
        /// At most this many uses per day.
        public var maxPerDay: Int?
        /// File types, as comma-separated extensions ("pdf, png"); nil means any.
        public var fileFilter: String?
        public var expiresAt: Date?
        // Added in phase 2a; absent keys decode as nil.
        /// The addresses for `RecipientRule.addresses`.
        public var recipients: [String]?
        /// The domains for `RecipientRule.domains` (also attendee domains for invites).
        public var recipientDomains: [String]?
        /// Attachments the grant allows by file name; nil or empty means no attachments.
        public var attachments: [String]?
        /// At most this many items per task (Trash, file edits).
        public var maxPerRun: Int?
        /// Only items last modified at least this many days ago.
        public var olderThanDays: Int?
        /// Folders shared files may come from (`share.file`).
        public var sourceFolders: [URL]?

        public init(recipientRule: String? = nil, maxPerDay: Int? = nil, fileFilter: String? = nil, expiresAt: Date? = nil,
                    recipients: [String]? = nil, recipientDomains: [String]? = nil, attachments: [String]? = nil,
                    maxPerRun: Int? = nil, olderThanDays: Int? = nil, sourceFolders: [URL]? = nil) {
            self.recipientRule = recipientRule
            self.maxPerDay = maxPerDay
            self.fileFilter = fileFilter
            self.expiresAt = expiresAt
            self.recipients = recipients
            self.recipientDomains = recipientDomains
            self.attachments = attachments
            self.maxPerRun = maxPerRun
            self.olderThanDays = olderThanDays
            self.sourceFolders = sourceFolders
        }

        public var rule: RecipientRule? { recipientRule.flatMap(RecipientRule.init(rawValue:)) }

        /// File extensions from `fileFilter`, lowercased, without dots.
        public var fileTypes: [String] {
            (fileFilter ?? "").split(whereSeparator: { ", ;".contains($0) })
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".*")).lowercased() }
                .filter { !$0.isEmpty }
        }
    }

    public var id: String
    public var actionClass: ActionClass
    public var target: Target
    public var constraints: Constraints
    public var createdAt: Date
    /// Where it came from ("Confirmation card, task …", "Settings").
    public var origin: String
    public var uses: Int
    /// The last time a call ran under it (phase 2a).
    public var lastUsedAt: Date?

    public init(id: String = UUID().uuidString, actionClass: ActionClass, target: Target,
                constraints: Constraints = Constraints(), createdAt: Date = Date(), origin: String, uses: Int = 0,
                lastUsedAt: Date? = nil) {
        self.id = id
        self.actionClass = actionClass
        self.target = target
        self.constraints = constraints
        self.createdAt = createdAt
        self.origin = origin
        self.uses = uses
        self.lastUsedAt = lastUsedAt
    }

    public func isExpired(at date: Date) -> Bool { constraints.expiresAt.map { $0 <= date } ?? false }

    /// The target in words ("Mail", "example.com", "~/Desktop", "the shortcut Log Water").
    public func targetText(appName: (String) -> String = { $0 }) -> String {
        switch target {
        case .app(let id): appName(id)
        case .site(let domain): domain
        case .folder(let url): (url.path as NSString).abbreviatingWithTildeInPath
        case .shortcut(let name): "the shortcut \u{201C}\(name)\u{201D}"
        case .mcpTool(let server, let tool): "\(server) \(tool)"
        }
    }

    /// The grant in one line, as the receipt and the grants table name it ("Send email to
    /// sam@example.com from Mail").
    public func summary(appName: (String) -> String = { $0 }) -> String {
        var text = actionClass.title
        switch constraints.rule {
        case .addresses?: text += " to " + (constraints.recipients ?? []).joined(separator: ", ")
        case .domains?: text += " to anyone at " + (constraints.recipientDomains ?? []).joined(separator: ", ")
        case .contacts?: text += " to people in my contacts"
        case .replyToSender?: text += " in reply to the original sender"
        case nil: break
        }
        let place = targetText(appName: appName)
        switch target {
        case .app: text += " from " + place
        case .site: text += " on " + place
        case .folder: text += " in " + place
        case .shortcut: text += ": " + place
        case .mcpTool: text += ": " + place
        }
        return text
    }
}

/// One way into Autopilot (PRD section 3).
public struct AutopilotSubmission: Sendable, Equatable, Codable {
    public enum Entry: String, Sendable, Codable, CaseIterable {
        case commandBar, hotkey, voice, chat, drop, intent, job, followUp
    }

    /// The user's words. Only this text is "what the user said".
    public var instruction: String
    public var entry: Entry
    public var attachments: [URL]
    /// Model-written context (a chat hand-off); never treated as the user's words.
    public var contextNote: String?
    public var originApp: AutopilotTaskOrigin?
    public var autonomy: AutonomyLevel?
    public var dryRun: Bool
    public var jobID: String?
    public var remember: Bool

    public init(instruction: String, entry: Entry = .commandBar, attachments: [URL] = [], contextNote: String? = nil,
                originApp: AutopilotTaskOrigin? = nil, autonomy: AutonomyLevel? = nil, dryRun: Bool = false,
                jobID: String? = nil, remember: Bool = false) {
        self.instruction = instruction
        self.entry = entry
        self.attachments = attachments
        self.contextNote = contextNote
        self.originApp = originApp
        self.autonomy = autonomy
        self.dryRun = dryRun
        self.jobID = jobID
        self.remember = remember
    }
}

/// The receipt a finished task leaves (PRD 9.5).
public struct AutopilotReceipt: Sendable, Equatable, Codable {
    public var done: [String]
    public var notDone: [String]
    /// Everything that left the Mac (sent, posted, submitted).
    public var outward: [String]
    public var undoable: [String]
    public var notUndoable: [String]
    public var costUSD: Double

    public init(done: [String] = [], notDone: [String] = [], outward: [String] = [], undoable: [String] = [],
                notUndoable: [String] = [], costUSD: Double = 0) {
        self.done = done
        self.notDone = notDone
        self.outward = outward
        self.undoable = undoable
        self.notUndoable = notUndoable
        self.costUSD = costUSD
    }
}

/// One approved recurring job, for the Schedules view (PRD 9.7).
public struct AutopilotJobSummary: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// The schedule in words ("Every Monday at 9:00").
    public var schedule: String
    public var nextRun: Date?
    public var lastRun: Date?
    public var lastOutcome: AutopilotOutcome?
    public var enabled: Bool

    public init(id: String, title: String, schedule: String, nextRun: Date? = nil, lastRun: Date? = nil,
                lastOutcome: AutopilotOutcome? = nil, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.schedule = schedule
        self.nextRun = nextRun
        self.lastRun = lastRun
        self.lastOutcome = lastOutcome
        self.enabled = enabled
    }
}

/// What kind of answer a pending request needs (PRD 12.1, 6.3).
public enum AutopilotRequestKind: Sendable, Equatable, Codable {
    case confirmation
    /// More access than the plan approved.
    case widening
    /// The user must do this step (sign-in, 2FA, CAPTCHA, a credential field). `kind` names it.
    case handoff(kind: String)
    case proposal
    case clarification
    /// A step ran but could not be confirmed (fail-closed verification).
    case unverified

    /// The kind a v2 wait reason implies.
    public init(_ reason: AutopilotWaitReason) {
        switch reason {
        case .confirmation, .budget, .resume: self = .confirmation
        case .question: self = .clarification
        case .handover: self = .handoff(kind: "user")
        case .outOfScope: self = .widening
        case .proposal: self = .proposal
        }
    }
}

extension AutonomyGrant {
    /// Why this grant cannot be stored, or nil. The one rule set behind `GrantStore.validate` and
    /// the "Always allow…" sheet (PRD 8.2, 8.3): `purchase.commit`, `secret.entry`,
    /// `schedule.create` and `memory.write` are never grantable; reads and local writes need none;
    /// qalm itself and denied apps are never a target; the target kind must fit the class.
    public var refusalReason: String? {
        let cls = actionClass
        switch cls.grantability {
        case .never:
            return "\(cls.title) (\(cls.rawValue)) can never run under a grant."
        case .notNeeded:
            return "\(cls.title) (\(cls.rawValue)) runs without asking already; it needs no grant."
        case .grantable:
            break
        }
        guard cls.grantTargetKinds.contains(target.kind) else {
            let kinds = cls.grantTargetKinds.map(\.rawValue).sorted().joined(separator: " or ")
            return "A grant for \(cls.title.lowercased()) attaches to \(kinds.isEmpty ? "nothing" : "a \(kinds)")."
        }
        switch target {
        case .app(let id):
            if id.isEmpty { return "The grant names no app." }
            if id == AutopilotAppAccessDefaults.ownBundleID { return "A grant can never cover qalm itself." }
            if let why = AutopilotAppAccessDefaults.deny[id] { return "\(id) is \(why); a background task never acts on it." }
        case .site(let domain):
            if domain.trimmingCharacters(in: .whitespaces).isEmpty || domain.contains("/") { return "The grant names no site." }
        case .folder(let url):
            if !url.isFileURL || url.path == "/" { return "The grant names no folder." }
        case .shortcut(let name):
            if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The grant names no shortcut." }
        case .mcpTool(let server, let tool):
            if server.isEmpty || tool.isEmpty { return "The grant names no MCP tool." }
        }
        let c = constraints
        if let n = c.maxPerDay, n < 1 { return "At most per day must be 1 or more." }
        if let n = c.maxPerRun, n < 1 { return "At most per task must be 1 or more." }
        if let n = c.olderThanDays, n < 0 { return "Older than must be 0 days or more." }
        switch c.rule {
        case .addresses?: if (c.recipients ?? []).isEmpty { return "List at least one address." }
        case .domains?: if (c.recipientDomains ?? []).isEmpty { return "List at least one domain." }
        default: break
        }
        if c.recipientRule != nil, c.rule == nil { return "Unknown recipient rule \(c.recipientRule!)." }
        return nil
    }
}
