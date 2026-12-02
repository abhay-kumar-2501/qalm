import Foundation

// The shared, source-agnostic UI-tree core (Phase 3 design §0A.1, UI-tree design §5). Web DOM,
// AX, CDP and VM sources report `RawTree`s; nothing here knows which one it is talking to.

/// An element's identity while it lives, unique among live elements: web "d7:412"
/// (document:element); AX a token from the source's own CFEqual-checked registry. The core drops
/// a repeated id within one walk (the first wins).
public struct SourceIdentity: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public init(stringLiteral raw: String) { self.raw = raw }
    public init(from decoder: any Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

/// What any source reports for one element, already filtered for visibility.
public struct RawUINode: Sendable, Equatable, Codable {
    public var id: SourceIdentity
    public var parent: SourceIdentity?
    public var role: String
    /// At most 80 characters. Value is never read for secret fields.
    public var name: String
    public var value: String?
    /// disabled, checked, selected, expanded, required, invalid, secure, opaque, focused.
    public var flags: [String]
    /// Fingerprint for bounded re-resolution. A key change retires the ref, so build it from stable
    /// anchors and leave out volatile text. Web: role | id, name, data-testid or href path |
    /// landmark chain, using the accessible name (digit runs normalised) only with no anchor. AX:
    /// role | subrole | identifier | label | chain of ancestor roles.
    public var key: String
    /// Source-specific, printed as flags ("offsite": "dhl.de").
    public var extra: [String: String]

    public init(id: SourceIdentity, parent: SourceIdentity? = nil, role: String, name: String = "", value: String? = nil,
                flags: [String] = [], key: String, extra: [String: String] = [:]) {
        (self.id, self.parent, self.role, self.name, self.value) = (id, parent, role, name, value)
        (self.flags, self.key, self.extra) = (flags, key, extra)
    }

    /// `extra` may be omitted on the wire.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (id, parent, role) = (try c.decode(SourceIdentity.self, forKey: .id), try c.decodeIfPresent(SourceIdentity.self, forKey: .parent),
                              try c.decode(String.self, forKey: .role))
        (name, value, flags) = (try c.decode(String.self, forKey: .name), try c.decodeIfPresent(String.self, forKey: .value),
                                try c.decode([String].self, forKey: .flags))
        (key, extra) = (try c.decode(String.self, forKey: .key), try c.decodeIfPresent([String: String].self, forKey: .extra) ?? [:])
    }
}

/// One walk, wire format `qalm.uitree/1`. Nodes are in pre-order (a parent before its children).
public struct RawTree: Sendable, Equatable, Codable {
    public static let family = "qalm.uitree", formatVersion = 1
    public var format = "\(family)/\(formatVersion)"
    /// Document or window generation: a new epoch retires every ref.
    public var epoch: String
    public var nodes: [RawUINode]
    public var truncated: Bool

    public init(epoch: String, nodes: [RawUINode], truncated: Bool = false) {
        (self.epoch, self.nodes, self.truncated) = (epoch, nodes, truncated)
    }

    /// The same tree without repeated ids (the first wins), as the core requires.
    public func uniqued() -> RawTree {
        var ids = Set<SourceIdentity>()
        var copy = self
        copy.nodes = nodes.filter { ids.insert($0.id).inserted }
        return copy
    }

    /// Decodes version N or N−1 (`qalm.uitree/0`, migrated); a newer version is refused, never guessed.
    public static func decode(_ data: Data) throws -> RawTree {
        switch try WireFormat.version(of: data, family: family, current: formatVersion) {
        case formatVersion: return try JSONDecoder().decode(RawTree.self, from: data)
        default: return migrate(try JSONDecoder().decode(V0.self, from: data))
        }
    }

    /// `qalm.uitree/0`: the pre-v3 snapshot shape (AX `label`, no epoch, key or extras).
    public struct V0: Sendable, Codable {
        public struct Node: Sendable, Codable {
            public var id: String, parent: String?, role: String, label: String, value: String?, flags: [String]?
        }
        public var nodes: [Node]
        public var truncated: Bool?
    }

    public static func migrate(_ old: V0) -> RawTree {
        RawTree(epoch: "0", nodes: old.nodes.map {
            RawUINode(id: SourceIdentity($0.id), parent: $0.parent.map { SourceIdentity($0) }, role: $0.role,
                      name: $0.label, value: $0.value, flags: $0.flags ?? [], key: "\($0.role)|\($0.label)")
        }, truncated: old.truncated ?? false)
    }
}

/// Every wire file carries `format: "<family>/<version>"` (§0A.4). Readers accept N and N−1.
public enum WireFormat {
    public static func version(of data: Data, family: String, current: Int, oldest: Int? = nil) throws -> Int {
        struct Head: Decodable { var format: String? }
        let format = try JSONDecoder().decode(Head.self, from: data).format ?? ""
        let parts = format.split(separator: "/")
        guard parts.count == 2, parts[0] == family, let v = Int(parts[1]) else { throw UITreeError.unsupportedFormat(format) }
        if v > current { throw UITreeError.newerFormat(format) }
        guard v >= (oldest ?? current - 1) else { throw UITreeError.unsupportedFormat(format) }
        return v
    }

    /// Sorted keys, so golden files compare byte for byte.
    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

/// A short, stable, never-reused element number (UI-tree design §1.4).
public struct UIRef: Hashable, Sendable, Codable, Comparable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public let raw: Int
    public init(_ raw: Int) { self.raw = raw }
    public init(integerLiteral raw: Int) { self.raw = raw }
    public init(from decoder: any Decoder) throws { raw = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
    public static func < (a: UIRef, b: UIRef) -> Bool { a.raw < b.raw }
    public var description: String { "\(raw)" }
}

/// A pruned, model-facing node. `key` is kept for `resolve(key:)` and never printed.
public struct UINode: Sendable, Equatable, Codable {
    public var ref: UIRef, parent: UIRef?, depth: Int
    public var role: String, name: String, value: String?, flags: [String], key: String
}

/// The shared actions; a source's own actions go through `custom` (web: key, back, attach, download).
public enum UIAction: Sendable, Hashable, Codable {
    case press, menu, set(String), increment(Int), decrement(Int), select, check, uncheck
    case expand, collapse, show, pick, confirm, cancel
    case custom(name: String, value: String?)

    /// The verb printed in a diff header.
    public var name: String {
        if case .custom(let name, _) = self { return name }
        return String(String(describing: self).prefix { $0 != "(" })
    }
}

public enum UITreeError: Error, Sendable, Equatable, LocalizedError {
    /// The ref's element is gone and no single re-created element has its key: it can only fail.
    case stale(UIRef)
    /// The ref is from before a navigation; carries the new tree's text.
    case pageChanged(UIRef, newTree: String)
    /// The element is not what the model saw, or what the call was confirmed against; nothing was done.
    case targetChanged(UIRef)
    /// Thrown by a source's `facts` when the element no longer exists (the only error that leads
    /// to re-resolution by key).
    case targetGone
    case actionFailed(String)
    case unsupportedFormat(String)
    /// Written by a newer app: left untouched and reported.
    case newerFormat(String)

    public var errorDescription: String? {
        switch self {
        case .stale, .targetGone: "That item is no longer there. Read again to find it."
        case .pageChanged(_, let tree): "The page changed. Here is the new page.\n\(tree)"
        case .targetChanged: "That item changed after you looked at it, so nothing was done. Read again to see it now."
        case .actionFailed(let reason): "That did not work: \(reason)"
        case .unsupportedFormat: "This file is in a format qalm cannot read."
        case .newerFormat: "This file was saved by a newer version of qalm, so it was left as it is."
        }
    }
}
