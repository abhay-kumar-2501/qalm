import CoreGraphics
import Foundation

/// What one read of an element returns: everything a snapshot line needs. The live driver reads
/// it in one batched call (`AXUIElementCopyMultipleAttributeValues`) plus the action names.
public struct AXNodeAttributes: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var label: String
    /// Never read for secure fields.
    public var value: String?
    public var identifier: String?
    public var placeholder: String?
    public var enabled: Bool
    public var actions: [String]
    public var frame: CGRect?

    public var isSecure: Bool { subrole == "AXSecureTextField" || role == "AXSecureTextField" }

    public init(role: String, subrole: String? = nil, label: String = "", value: String? = nil, identifier: String? = nil,
                placeholder: String? = nil, enabled: Bool = true, actions: [String] = [], frame: CGRect? = nil) {
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.identifier = identifier
        self.placeholder = placeholder
        self.enabled = enabled
        self.actions = actions
        self.frame = frame
    }
}

extension AXNode {
    public init(id: Int, depth: Int, attributes a: AXNodeAttributes, isDefaultButton: Bool) {
        self.init(id: id, depth: depth, role: a.role, subrole: a.subrole, label: a.label,
                  value: a.isSecure ? nil : a.value.map { String($0.prefix(AXSnapshot.maxValueCharacters)) },
                  identifier: a.identifier, placeholder: a.placeholder, enabled: a.enabled, actions: a.actions,
                  frame: a.frame, isSecure: a.isSecure, isDefaultButton: isDefaultButton)
    }
}

extension AXControlFingerprint {
    public init(_ a: AXNodeAttributes) {
        self.init(role: a.role, subrole: a.subrole, identifier: a.identifier, label: a.label, enabled: a.enabled)
    }
}

/// Where a walk reads elements from: the Accessibility API in the live driver, a fake tree in
/// tests. Reads only; acting stays in `LiveAXDriver`.
public protocol AXTreeSource {
    associatedtype Element
    /// One read of the element and its children; nil when the element no longer exists.
    func read(_ element: Element) -> (attributes: AXNodeAttributes, children: [Element])?
    /// The same UI element (`CFEqual` for `AXUIElement`).
    func isSame(_ a: Element, _ b: Element) -> Bool
    /// Consistent with `isSame` (`CFHash` for `AXUIElement`).
    func hashValue(of element: Element) -> Int
}

/// One app's refs (design note §1.4, Phase 0). A ref is a small integer from a counter that no
/// walk resets. It is assigned the first time an element is seen and stays with that element
/// across walks while it is the same element (`isSame`) with the same role, subrole, identifier,
/// label and chain of ancestor roles. A ref is never reused: when its element changes identity
/// the ref is retired, so a stale ref can only fail, never mean another element. Walks only add
/// refs; nothing a walk does renumbers or replaces the map, so a call prepared (and confirmed)
/// against a ref still resolves to the same element at execute.
public struct AXRefSession<Element> {
    struct Identity: Equatable {
        var role: String
        var subrole: String?
        var identifier: String?
        var label: String
        var path: [String]
    }

    struct Entry {
        var element: Element
        var identity: Identity
        var hash: Int
    }

    /// Past this many live refs the oldest are retired (they then fail as stale; never reused).
    public static var maxRetained: Int { 20_000 }

    private(set) public var nextRef = 1
    private var entries: [Int: Entry] = [:]
    private var buckets: [Int: [Int]] = [:]

    public init() {}

    public var liveRefCount: Int { entries.count }

    /// The element a ref names, if the ref is live.
    public func element(_ ref: Int) -> Element? { entries[ref]?.element }

    /// The ref for `element`: its existing ref when it is the same element with the same
    /// identity, else a new one (retiring the old ref of the same element).
    public mutating func ref<S: AXTreeSource>(for element: Element, attributes a: AXNodeAttributes, path: [String],
                                              source: S) -> Int where S.Element == Element {
        let identity = Identity(role: a.role, subrole: a.subrole, identifier: a.identifier, label: a.label, path: path)
        let hash = source.hashValue(of: element)
        for ref in buckets[hash] ?? [] {
            guard let entry = entries[ref], source.isSame(entry.element, element) else { continue }
            if entry.identity == identity { return ref }
            retire(ref)
        }
        let ref = nextRef
        nextRef += 1
        entries[ref] = Entry(element: element, identity: identity, hash: hash)
        buckets[hash, default: []].append(ref)
        if entries.count > Self.maxRetained {
            for old in entries.keys.sorted().prefix(entries.count - Self.maxRetained) { retire(old) }
        }
        return ref
    }

    /// Retires a ref for good.
    public mutating func retire(_ ref: Int) {
        guard let entry = entries.removeValue(forKey: ref) else { return }
        buckets[entry.hash]?.removeAll { $0 == ref }
        if buckets[entry.hash]?.isEmpty == true { buckets[entry.hash] = nil }
    }

    /// The element for a call on `ref`. With `expecting` (what the call was prepared and
    /// confirmed against), the element is re-read and must still exist and match; otherwise the
    /// call is refused with `targetChanged`. Never resolves to any other element.
    public func resolve<S: AXTreeSource>(_ ref: Int, expecting: AXControlFingerprint?,
                                         source: S) throws -> Element where S.Element == Element {
        guard let entry = entries[ref] else {
            throw expecting == nil ? AXDriverError.staleNode(ref) : AXDriverError.targetChanged(ref)
        }
        if let expecting {
            guard let now = source.read(entry.element), AXControlFingerprint(now.attributes) == expecting else {
                throw AXDriverError.targetChanged(ref)
            }
        }
        return entry.element
    }

    /// A depth-first walk from `root` (a window), so each node's children follow it in the
    /// snapshot text. Stops at `AXSnapshot.maxNodes` nodes or about `maxCharacters` characters.
    public mutating func walk<S: AXTreeSource>(root: Element, source: S, defaultButton: Element?,
                                               checkCancellation: () throws -> Void = {}) throws
        -> (nodes: [AXNode], truncated: Bool) where S.Element == Element {
        var nodes: [AXNode] = []
        var truncated = false
        var characters = 0
        var stack: [(element: Element, depth: Int, path: [String])] = [(root, 0, [])]
        while let next = stack.popLast() {
            let (element, depth, path) = (next.element, next.depth, next.path)
            try checkCancellation()
            if nodes.count >= AXSnapshot.maxNodes || characters >= AXSnapshot.maxCharacters { truncated = true; break }
            guard let read = source.read(element) else { continue }
            let (attributes, children) = (read.attributes, read.children)
            let ref = ref(for: element, attributes: attributes, path: path, source: source)
            let isDefault = defaultButton.map { source.isSame($0, element) } ?? false
            let node = AXNode(id: ref, depth: depth, attributes: attributes, isDefaultButton: isDefault)
            nodes.append(node)
            characters += node.label.count + (node.value?.count ?? 0) + 40
            let childPath = path + [attributes.role]
            for child in children.reversed() { stack.append((child, depth + 1, childPath)) }
        }
        return (nodes, truncated)
    }
}
