import Foundation
import QalmCore

// Storage (10B.4): `automations.json` (the rules) and `automation-log.json` (the last 200 runs)
// in the app's Application Support folder. Both are plain, human-readable JSON written
// atomically. A damaged rules file is first copied aside (`automations-damaged-<time>.json`) so
// the next save cannot lose the rules in it. Nothing is registered with macOS.

/// How one action ended (10B.4 "Run log").
public enum ActionOutcomeKind: String, Codable, Sendable {
    case ran, skipped, failed, declined, expired, rateLimited, loopGuarded

    /// The words the pane shows (the raw value is the stored form).
    public var displayName: String {
        switch self {
        case .ran: "Ran"
        case .skipped: "Skipped"
        case .failed: "Failed"
        case .declined: "Declined"
        case .expired: "No answer"
        case .rateLimited: "Too frequent"
        case .loopGuarded: "Loop stopped"
        }
    }
}

public struct ActionLogEntry: Codable, Equatable, Sendable {
    public var verb: String
    public var outcome: ActionOutcomeKind
    /// Error text or the verb's result, at most 500 characters. Never clipboard content.
    public var detail: String?

    public init(verb: String, outcome: ActionOutcomeKind, detail: String? = nil) {
        self.verb = verb
        self.outcome = outcome
        self.detail = detail.map { String($0.prefix(RunLogEntry.maxDetailCharacters)) }
    }
}

public struct RunLogEntry: Codable, Equatable, Identifiable, Sendable {
    public static let maxDetailCharacters = 500
    public static let capacity = 200

    public var id: UUID
    public var date: Date
    public var ruleID: String
    public var ruleName: String
    /// The trigger's value as shown to the user ("19%", "AirPods Pro", "manual").
    public var trigger: String
    /// The overall result: `ran` when every action ran, otherwise the first problem's kind.
    public var result: ActionOutcomeKind
    public var actions: [ActionLogEntry]

    public init(id: UUID = UUID(), date: Date, ruleID: String, ruleName: String, trigger: String,
                result: ActionOutcomeKind, actions: [ActionLogEntry]) {
        self.id = id
        self.date = date
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.trigger = String(trigger.prefix(120))
        self.result = result
        self.actions = actions
    }
}

struct RunLogFile: Codable {
    static let schema = "qalm.automation-log/1"
    var schema = RunLogFile.schema
    var runs: [RunLogEntry]
}

/// Reads and writes the two files. Writes are atomic (`Data.write(options: .atomic)`); a failure
/// is returned to the caller, which shows it in the pane.
@MainActor public final class RuleStore {
    public let rulesURL: URL
    public let logURL: URL
    private let log: Log
    /// Set when a rules file exists but could be neither read nor copied aside: saving would
    /// overwrite rules that may still be recoverable, so saves are refused until relaunch.
    public private(set) var savesBlocked = false
    static let blockedMessage = "Your rules file couldn't be read. qalm won't change it, so nothing in it is lost."

    public convenience init(directory: URL, log: Log = Log()) {
        self.init(rulesURL: directory.appendingPathComponent("automations.json"),
                  logURL: directory.appendingPathComponent("automation-log.json"), log: log)
    }

    public init(rulesURL: URL, logURL: URL, log: Log = Log()) {
        self.rulesURL = rulesURL
        self.logURL = logURL
        self.log = log
    }

    /// The saved rules, or none when the file is absent or damaged. A damaged file is copied
    /// aside first, so the next save cannot lose it; if it cannot be copied (or not even read),
    /// saves are blocked and the file is left exactly as it is.
    public func loadRules() -> (rules: [Rule], error: String?) {
        savesBlocked = false
        guard FileManager.default.fileExists(atPath: rulesURL.path) else { return ([], nil) }
        guard let data = try? Data(contentsOf: rulesURL) else {
            log.error("automations.json exists but cannot be read", category: "automations")
            savesBlocked = true
            return ([], Self.blockedMessage)
        }
        do {
            return (try RulesCoding.decodeRules(data), nil)
        } catch {
            log.error("automations.json is unreadable: \(error.localizedDescription)", category: "automations")
            guard let copy = backUpDamaged(data) else {
                savesBlocked = true
                return ([], Self.blockedMessage)
            }
            return ([], "Your rules file was damaged, so no rules were loaded. A copy was saved as \(copy.lastPathComponent) in the same folder.")
        }
    }

    /// Writes `data` to a new `automations-damaged-<time>.json` next to the rules file. Never
    /// replaces an existing file, and reuses the newest copy when it holds the same bytes (the
    /// same damaged file seen at every launch makes one copy).
    private func backUpDamaged(_ data: Data) -> URL? {
        let folder = rulesURL.deletingLastPathComponent()
        let existing = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("automations-damaged-") && $0.hasSuffix(".json") }
        if let newest = existing.max(by: { a, b in Self.damagedOrder(a) < Self.damagedOrder(b) }) {
            let url = folder.appendingPathComponent(newest)
            if (try? Data(contentsOf: url)) == data { return url }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        for suffix in ["", "-2", "-3", "-\(UUID().uuidString.prefix(8))"] {
            let url = folder.appendingPathComponent("automations-damaged-\(stamp)\(suffix).json")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch {
                continue
            }
        }
        log.error("Could not copy the damaged automations.json aside", category: "automations")
        return nil
    }

    /// Sorts copy names by time stamp, then by their "-2", "-3" suffix.
    private static func damagedOrder(_ name: String) -> (String, Int) {
        let core = name.dropFirst("automations-damaged-".count).dropLast(".json".count)
        let stamp = String(core.prefix(15))   // yyyyMMdd-HHmmss
        let suffix = core.dropFirst(15)
        return (stamp, suffix.isEmpty ? 1 : Int(suffix.dropFirst()) ?? 9)
    }

    @discardableResult
    public func saveRules(_ rules: [Rule]) -> String? {
        guard !savesBlocked else { return Self.blockedMessage }
        return write(try? RulesCoding.encoder().encode(RulesFile(rules: rules)), to: rulesURL)
    }

    public func loadLog() -> [RunLogEntry] {
        guard let data = try? Data(contentsOf: logURL),
              let file = try? RulesCoding.decoder().decode(RunLogFile.self, from: data) else { return [] }
        return Array(file.runs.suffix(RunLogEntry.capacity))
    }

    @discardableResult
    public func saveLog(_ runs: [RunLogEntry]) -> String? {
        let file = RunLogFile(runs: Array(runs.suffix(RunLogEntry.capacity)))
        return write(try? RulesCoding.encoder().encode(file), to: logURL)
    }

    /// Returns an error message, or nil on success. A missing folder is created (0700) through
    /// Core's `ensureDirectory(at:)`; this target never creates folders itself.
    private func write(_ data: Data?, to url: URL) -> String? {
        guard let data else { return "Could not encode \(url.lastPathComponent)" }
        do {
            try FileManager.default.ensureDirectory(at: url.deletingLastPathComponent())
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            log.error("Could not write \(url.lastPathComponent): \(error.localizedDescription)", category: "automations")
            return "Could not save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
