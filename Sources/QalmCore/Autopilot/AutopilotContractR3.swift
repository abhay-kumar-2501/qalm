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
}

/// A standing permission for one action class on one target (PRD 8.2).
public struct AutonomyGrant: Sendable, Equatable, Codable, Identifiable {
    public enum Target: Sendable, Equatable, Codable, Hashable {
        case app(String)
        case site(String)
        case folder(URL)
        case shortcut(String)
        case mcpTool(server: String, tool: String)
    }

    public struct Constraints: Sendable, Equatable, Codable {
        /// Who may receive ("only @uni.edu", "only people in this thread").
        public var recipientRule: String?
        public var maxPerDay: Int?
        /// File filter ("*.pdf").
        public var fileFilter: String?
        public var expiresAt: Date?

        public init(recipientRule: String? = nil, maxPerDay: Int? = nil, fileFilter: String? = nil, expiresAt: Date? = nil) {
            self.recipientRule = recipientRule
            self.maxPerDay = maxPerDay
            self.fileFilter = fileFilter
            self.expiresAt = expiresAt
        }
    }

    public var id: String
    public var actionClass: ActionClass
    public var target: Target
    public var constraints: Constraints
    public var createdAt: Date
    /// Where it came from ("confirmation of task …", "Settings").
    public var origin: String
    public var uses: Int

    public init(id: String = UUID().uuidString, actionClass: ActionClass, target: Target,
                constraints: Constraints = Constraints(), createdAt: Date = Date(), origin: String, uses: Int = 0) {
        self.id = id
        self.actionClass = actionClass
        self.target = target
        self.constraints = constraints
        self.createdAt = createdAt
        self.origin = origin
        self.uses = uses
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
