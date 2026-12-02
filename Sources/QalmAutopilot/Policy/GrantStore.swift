import Foundation
import QalmCore

/// The standing grants (PRD 8.2), kept in `grants.json` (`qalm.grants/1`) next to the task
/// folders: `~/Library/Application Support/qalm/Autopilot/grants.json`.
///
/// Who may write: only the engine's `saveGrant`, `revokeGrant` and the `.grant` answer to a
/// confirmation card the engine itself raised, all reached from the UI on the user's clicks
/// (`AutopilotControlling`). No tool receives the store: `AutopilotToolCallContext` carries only the
/// read-only `grantUsed`, and the file sits under `~/Library`, which every file tool refuses.
/// `recordUse` only counts uses of a grant that already exists.
@MainActor public final class GrantStore {
    public static let schema = "qalm.grants/1"

    /// The file on disk, nil for an in-memory store (tests, the default environment).
    public let fileURL: URL?
    public private(set) var grants: [AutonomyGrant] = []
    /// Per grant id: use times in the last 24 hours (the per-day constraint).
    private(set) var recentUses: [String: [Date]] = [:]
    private let now: @Sendable () -> Date

    struct File: Codable {
        var schema: String
        var grants: [AutonomyGrant]
        var uses: [String: [Date]]
    }

    public init(fileURL: URL? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
        load()
    }

    /// `<settings>/Autopilot/grants.json`.
    public nonisolated static func url(in settingsDirectory: URL) -> URL {
        settingsDirectory.appendingPathComponent("Autopilot/grants.json")
    }

    // MARK: Validation

    /// Why `grant` cannot be stored, or nil. Fixed in code (PRD 8.2, 8.3): `purchase.commit`,
    /// `secret.entry`, `schedule.create` and `memory.write` are never grantable; reads and local
    /// writes need none; qalm itself and denied apps are never a target; the target kind must fit
    /// the class.
    public nonisolated static func validate(_ grant: AutonomyGrant) -> String? {
        let cls = grant.actionClass
        switch cls.grantability {
        case .never:
            return "\(cls.title) (\(cls.rawValue)) can never run under a grant."
        case .notNeeded:
            return "\(cls.title) (\(cls.rawValue)) runs without asking already; it needs no grant."
        case .grantable:
            break
        }
        guard cls.grantTargetKinds.contains(grant.target.kind) else {
            let kinds = cls.grantTargetKinds.map(\.rawValue).sorted().joined(separator: " or ")
            return "A grant for \(cls.title.lowercased()) attaches to \(kinds.isEmpty ? "nothing" : "a \(kinds)")."
        }
        switch grant.target {
        case .app(let id):
            if id.isEmpty { return "The grant names no app." }
            if id == AutopilotAppAccessDefaults.ownBundleID { return "A grant can never cover qalm itself." }
            if let why = AutopilotAppAccessDefaults.deny[id] { return "\(id) is \(why); Autopilot never acts on it." }
        case .site(let domain):
            if domain.trimmingCharacters(in: .whitespaces).isEmpty || domain.contains("/") { return "The grant names no site." }
        case .folder(let url):
            if !url.isFileURL || url.path == "/" { return "The grant names no folder." }
        case .shortcut(let name):
            if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The grant names no shortcut." }
        case .mcpTool(let server, let tool):
            if server.isEmpty || tool.isEmpty { return "The grant names no MCP tool." }
        }
        let c = grant.constraints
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

    // MARK: Changes (the user's clicks only; see the type comment)

    /// Adds `grant`, or replaces the one with the same id keeping its use count. Returns why it
    /// was refused, or nil.
    @discardableResult public func save(_ grant: AutonomyGrant) -> String? {
        if let why = Self.validate(grant) { return why }
        var grant = grant
        if let i = grants.firstIndex(where: { $0.id == grant.id }) {
            grant.uses = grants[i].uses
            grant.lastUsedAt = grants[i].lastUsedAt
            grant.createdAt = grants[i].createdAt
            grants[i] = grant
        } else {
            grants.insert(grant, at: 0)
        }
        persist()
        return nil
    }

    public func revoke(id: String) {
        grants.removeAll { $0.id == id }
        recentUses[id] = nil
        persist()
    }

    /// Makes a grant expire now (it stays listed, unused, until revoked).
    public func expire(id: String) {
        guard let i = grants.firstIndex(where: { $0.id == id }) else { return }
        grants[i].constraints.expiresAt = now()
        persist()
    }

    // MARK: Use

    public func grant(id: String) -> AutonomyGrant? { grants.first { $0.id == id } }

    /// Grants for `actionClass` that have not expired.
    public func active(for actionClass: ActionClass, at date: Date) -> [AutonomyGrant] {
        grants.filter { $0.actionClass == actionClass && !$0.isExpired(at: date) }
    }

    /// Uses in the 24 hours before `date`.
    public func usesToday(id: String, at date: Date) -> Int {
        (recentUses[id] ?? []).filter { date.timeIntervalSince($0) < 24 * 3600 && $0 <= date }.count
    }

    /// Counts one use of an existing grant. Returns the updated grant.
    @discardableResult public func recordUse(id: String, at date: Date) -> AutonomyGrant? {
        guard let i = grants.firstIndex(where: { $0.id == id }) else { return nil }
        grants[i].uses += 1
        grants[i].lastUsedAt = date
        var times = (recentUses[id] ?? []).filter { date.timeIntervalSince($0) < 24 * 3600 }
        times.append(date)
        recentUses[id] = times
        persist()
        return grants[i]
    }

    // MARK: File

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(File.self, from: data), file.schema == Self.schema else { return }
        // A hand-edited file cannot smuggle in a grant the code would refuse.
        grants = file.grants.filter { Self.validate($0) == nil }
        recentUses = file.uses
    }

    private func persist() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let cutoff = now().addingTimeInterval(-24 * 3600)
        let uses = recentUses.mapValues { $0.filter { $0 > cutoff } }.filter { !$0.value.isEmpty }
        guard let data = try? encoder.encode(File(schema: Self.schema, grants: grants, uses: uses)) else { return }
        try? AtomicFile.write(data, to: fileURL)
    }
}
