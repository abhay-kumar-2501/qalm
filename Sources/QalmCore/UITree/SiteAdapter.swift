import Foundation

/// Help for one site, as data only (Phase 3 design §0A.2), wire format `qalm.siteadapter/1`.
/// Safety is monotonic: an adapter can add sign-in paths, purchase paths and commit words, never
/// lower a verdict, unmark a secret field, widen a navigation scope or grant anything.
public struct SiteAdapter: Sendable, Codable, Equatable {
    public static let family = "qalm.siteadapter", formatVersion = 1
    public var format = "\(family)/\(formatVersion)"
    public var id: String, version: Int
    /// Registrable domains.
    public var sites: [String]
    public var signInPaths: [String] = [], signedInText: String?
    public var purchasePaths: [String] = [], commitWords: [String] = []
    /// The consent banner's reject control, by accessible name.
    public var consentRejectName: String?
    /// Named starts: "bills" → "/account/invoices".
    public var entryPoints: [String: String] = [:]
    public var recipes: [SiteRecipe] = []
    /// An honest starting label for background fitness.
    public var background: String?

    public init(id: String, version: Int, sites: [String]) { (self.id, self.version, self.sites) = (id, version, sites) }

    /// Only `format`, `id`, `version` and `sites` are required.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ key: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: key) }
        (format, id, version) = (try c.decode(String.self, forKey: .format), try c.decode(String.self, forKey: .id),
                                 try c.decode(Int.self, forKey: .version))
        sites = try c.decode([String].self, forKey: .sites)
        (signInPaths, signedInText) = (try opt(.signInPaths) ?? [], try opt(.signedInText))
        (purchasePaths, commitWords) = (try opt(.purchasePaths) ?? [], try opt(.commitWords) ?? [])
        (consentRejectName, entryPoints) = (try opt(.consentRejectName), try opt(.entryPoints) ?? [:])
        (recipes, background) = (try opt(.recipes) ?? [], try opt(.background))
    }

    /// Accepts `qalm.siteadapter/1` only (there is no /0); a newer version is refused, never guessed.
    public static func decode(_ data: Data) throws -> SiteAdapter {
        _ = try WireFormat.version(of: data, family: family, current: formatVersion, oldest: formatVersion)
        return try JSONDecoder().decode(SiteAdapter.self, from: data)
    }
}

/// A named, replayable sequence of steps with a post-condition (`qalm.recipe/1`). Steps address
/// elements by `key`, never by ref.
public struct SiteRecipe: Sendable, Codable, Equatable {
    public struct Step: Sendable, Codable, Equatable {
        /// An entry point name to open, or an action name with the target's key.
        public var open: String?, act: String?, key: String?, value: String?, from: String?
        public init(open: String? = nil, act: String? = nil, key: String? = nil, value: String? = nil, from: String? = nil) {
            (self.open, self.act, self.key, self.value, self.from) = (open, act, key, value, from)
        }
    }
    public var name: String, params: [String], steps: [Step]
    public var postcondition: Postcondition?

    public init(name: String, params: [String] = [], steps: [Step], postcondition: Postcondition? = nil) {
        (self.name, self.params, self.steps, self.postcondition) = (name, params, steps, postcondition)
    }
}

/// Where adapters come from: a built-in list today, a skills folder in Phase 6.
public protocol SiteAdapterProviding: Sendable {
    func adapters() -> [SiteAdapter]
}
