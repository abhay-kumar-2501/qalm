import CryptoKit
import Foundation
import QalmCore

// The rule model (spec 10B.4 "Storage"): WHEN trigger [AND conditions] DO actions, stored as
// human-readable JSON with the schema `qalm.rules/1`.

/// A trigger or condition value that reads naturally in a rule file: `20`, `"Home"`, `true`.
public enum Scalar: Codable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Double.self) { self = .number(v); return }
        self = .string(try c.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        }
    }

    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var number: Double? {
        switch self {
        case .number(let v): v
        case .string(let v): Double(v)
        case .bool: nil
        }
    }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }

    /// How the value reads in a sentence: `20`, `Home`, `true`.
    public var text: String {
        switch self {
        case .string(let v): v
        case .number(let v): v == v.rounded() && abs(v) < 1e12 ? String(Int(v)) : String(v)
        case .bool(let v): v ? "true" : "false"
        }
    }
}

public struct Trigger: Codable, Equatable, Sendable {
    public var type: String
    public var params: [String: Scalar]

    public init(type: String, params: [String: Scalar] = [:]) {
        self.type = type
        self.params = params
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        type = try c.decode(String.self, forKey: .type)
        params = try c.decodeIfPresent([String: Scalar].self, forKey: .params) ?? [:]
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(type, forKey: .type)
        if !params.isEmpty { try c.encode(params, forKey: .params) }
    }

    private enum Keys: String, CodingKey { case type, params }
}

public enum CompareOp: String, Codable, CaseIterable, Sendable {
    case equal = "==", notEqual = "!=", less = "<", lessOrEqual = "<=", greater = ">", greaterOrEqual = ">="
    case contains

    public var words: String {
        switch self {
        case .equal: "is"
        case .notEqual: "is not"
        case .less: "is below"
        case .lessOrEqual: "is at most"
        case .greater: "is above"
        case .greaterOrEqual: "is at least"
        case .contains: "contains"
        }
    }
}

/// All conditions must hold when the trigger fires (10B.2).
public enum Condition: Codable, Equatable, Sendable {
    /// Any leaf compared with a value: on battery, battery above N, Wi-Fi is X, app running.
    case leaf(String, CompareOp, Scalar)
    /// Local time of day, `"HH:mm"` to `"HH:mm"`; a range that ends before it starts crosses midnight.
    case timeBetween(from: String, to: String)
    /// Calendar weekdays, 1 = Sunday ... 7 = Saturday.
    case weekdays([Int])
    /// "This rule has not run in the last N minutes."
    case notRunWithin(minutes: Int)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let leaf = try c.decodeIfPresent(String.self, forKey: .leaf) {
            self = .leaf(leaf, try c.decodeIfPresent(CompareOp.self, forKey: .op) ?? .equal,
                         try c.decode(Scalar.self, forKey: .value))
            return
        }
        switch try c.decode(String.self, forKey: .type) {
        case "timeBetween": self = .timeBetween(from: try c.decode(String.self, forKey: .from), to: try c.decode(String.self, forKey: .to))
        case "weekdays": self = .weekdays(try c.decode([Int].self, forKey: .days))
        case "notRunWithin": self = .notRunWithin(minutes: try c.decode(Int.self, forKey: .minutes))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown condition \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .leaf(let leaf, let op, let value):
            try c.encode(leaf, forKey: .leaf)
            try c.encode(op, forKey: .op)
            try c.encode(value, forKey: .value)
        case .timeBetween(let from, let to):
            try c.encode("timeBetween", forKey: .type)
            try c.encode(from, forKey: .from)
            try c.encode(to, forKey: .to)
        case .weekdays(let days):
            try c.encode("weekdays", forKey: .type)
            try c.encode(days, forKey: .days)
        case .notRunWithin(let minutes):
            try c.encode("notRunWithin", forKey: .type)
            try c.encode(minutes, forKey: .minutes)
        }
    }

    private enum Keys: String, CodingKey { case leaf, op, value, type, from, to, days, minutes }
}

/// One step of a rule: a verb ID and its parameters from the Core registry (10B.3).
public struct ActionSpec: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID = UUID()    // editor identity only; not stored
    public var verb: String
    public var params: [String: VerbValue]
    /// Keep going with the next action when this one fails (10B.4 "Order and failure").
    public var continueOnError: Bool

    public init(verb: String, params: [String: VerbValue] = [:], continueOnError: Bool = false) {
        self.verb = verb
        self.params = params
        self.continueOnError = continueOnError
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        verb = try c.decode(String.self, forKey: .verb)
        let stored = try c.decodeIfPresent([String: StoredValue].self, forKey: .params) ?? [:]
        params = stored.mapValues(\.value)
        continueOnError = try c.decodeIfPresent(Bool.self, forKey: .continueOnError) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(verb, forKey: .verb)
        try c.encode(params.mapValues(StoredValue.init), forKey: .params)
        if continueOnError { try c.encode(true, forKey: .continueOnError) }
    }

    public static func == (a: ActionSpec, b: ActionSpec) -> Bool {
        a.verb == b.verb && a.params == b.params && a.continueOnError == b.continueOnError
    }

    private enum Keys: String, CodingKey { case verb, params, continueOnError }
}

/// A `VerbValue` as a one-key object: `{"text": "Desk"}`, `{"number": 30}`, `{"duration": 600}`.
struct StoredValue: Codable, Sendable {
    var value: VerbValue
    init(_ value: VerbValue) { self.value = value }

    private enum Keys: String, CodingKey { case text, number, flag, choice, app, file, url, duration }

    init(from decoder: any Decoder) throws {
        // The spec's sketch writes plain scalars (`"layout": "Desk"`); accept them as text, number or flag.
        if let single = try? decoder.singleValueContainer() {
            if let v = try? single.decode(Bool.self) { value = .flag(v); return }
            if let v = try? single.decode(Double.self) { value = .number(v); return }
            if let v = try? single.decode(String.self) { value = .text(v); return }
        }
        let c = try decoder.container(keyedBy: Keys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .text) { value = .text(v) }
        else if let v = try c.decodeIfPresent(Double.self, forKey: .number) { value = .number(v) }
        else if let v = try c.decodeIfPresent(Bool.self, forKey: .flag) { value = .flag(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .choice) { value = .choice(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .app) { value = .app(bundleID: v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .file) { value = .file(URL(fileURLWithPath: v)) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .url), let u = URL(string: v) { value = .url(u) }
        else if let v = try c.decodeIfPresent(Double.self, forKey: .duration) { value = .duration(seconds: v) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unknown parameter value")) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch value {
        case .text(let v): try c.encode(v, forKey: .text)
        case .number(let v): try c.encode(v, forKey: .number)
        case .flag(let v): try c.encode(v, forKey: .flag)
        case .choice(let v): try c.encode(v, forKey: .choice)
        case .app(let v): try c.encode(v, forKey: .app)
        case .file(let v): try c.encode(v.path, forKey: .file)
        case .url(let v): try c.encode(v.absoluteString, forKey: .url)
        case .duration(let v): try c.encode(v, forKey: .duration)
        }
    }
}

public struct RuleLimits: Codable, Equatable, Sendable {
    /// The trigger must hold this long before the rule runs (default 2 s).
    public var debounceSeconds: Double
    /// Minimum gap between two runs of the rule (default 60 s).
    public var cooldownSeconds: Double
    /// At most this many runs in any rolling hour (default 12).
    public var maxPerHour: Int

    public init(debounceSeconds: Double = 2, cooldownSeconds: Double = 60, maxPerHour: Int = 12) {
        self.debounceSeconds = debounceSeconds
        self.cooldownSeconds = cooldownSeconds
        self.maxPerHour = maxPerHour
    }
}

public enum ConfirmMode: String, Codable, Sendable, CaseIterable {
    case none
    /// Raises an `automation.confirm` notice with Run and Skip for every run (10B.4 "Trust").
    case askEveryTime
}

public enum RuleOrigin: String, Codable, Sendable {
    case editor, template, imported
    /// Reserved for "Describe it to Claude" (10B.7, later).
    case claudeDraft
}

/// The user's one-time "trust this rule", bound to a hash of the rule and of any script it runs.
public struct Trust: Codable, Equatable, Sendable {
    public var hash: String
    public var date: Date
    public init(hash: String, date: Date) {
        self.hash = hash
        self.date = date
    }
}

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var createdBy: RuleOrigin
    public var trigger: Trigger
    public var conditions: [Condition]
    public var actions: [ActionSpec]
    public var limits: RuleLimits
    public var confirm: ConfirmMode
    public var trust: Trust?
    /// The template this rule came from, if any (informational).
    public var template: String?

    public init(id: String = UUID().uuidString, name: String, enabled: Bool = false, createdBy: RuleOrigin = .editor,
                trigger: Trigger, conditions: [Condition] = [], actions: [ActionSpec] = [],
                limits: RuleLimits = RuleLimits(), confirm: ConfirmMode = .none, trust: Trust? = nil,
                template: String? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.createdBy = createdBy
        self.trigger = trigger
        self.conditions = conditions
        self.actions = actions
        self.limits = limits
        self.confirm = confirm
        self.trust = trust
        self.template = template
    }

    /// The part of a rule that trust is bound to: everything that decides what runs and when.
    /// Name, enabled flag, origin, trust itself and the template label are left out.
    struct Executable: Codable {
        var trigger: Trigger
        var conditions: [Condition]
        var actions: [ActionSpec]
        var limits: RuleLimits
        var confirm: ConfirmMode
        var scriptDigests: [String]
    }

    /// SHA-256 over the canonical JSON of the executable part and the digests of any script files.
    func trustHash(scriptDigests: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = Executable(trigger: trigger, conditions: conditions, actions: actions, limits: limits,
                                 confirm: confirm, scriptDigests: scriptDigests)
        let data = (try? encoder.encode(payload)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The file format: `{"schema": "qalm.rules/1", "rules": [...]}`.
public struct RulesFile: Codable, Sendable {
    public static let schema = "qalm.rules/1"
    public var schema: String
    public var rules: [Rule]

    public init(rules: [Rule]) {
        self.schema = Self.schema
        self.rules = rules
    }
}

public enum RulesFileError: Error, Equatable, LocalizedError {
    case unreadable(String)
    case wrongSchema(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let why): "The rules file could not be read: \(why)"
        case .wrongSchema(let s): "Unsupported rules schema \"\(s)\" (expected \(RulesFile.schema))"
        }
    }
}

enum RulesCoding {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func decodeRules(_ data: Data) throws -> [Rule] {
        // Check the schema first so a future version gets a clear message, not a decoding error.
        struct Header: Decodable { var schema: String }
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: data) } catch {
            throw RulesFileError.unreadable("not a qalm rules file")
        }
        guard header.schema == RulesFile.schema else { throw RulesFileError.wrongSchema(header.schema) }
        do { return try decoder().decode(RulesFile.self, from: data).rules } catch {
            throw RulesFileError.unreadable(String(describing: error))
        }
    }
}
