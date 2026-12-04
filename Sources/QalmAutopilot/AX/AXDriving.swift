import CoreGraphics
import Foundation

/// One node of a compact AX snapshot (10A.3 `ax_snapshot`).
public struct AXNode: Sendable, Equatable {
    /// The node's ref: assigned the first time its element is seen, kept across walks while it
    /// is the same element, never reused for another (see `AXRefSession`).
    public var id: Int
    public var depth: Int
    public var role: String
    public var subrole: String?
    public var label: String
    /// At most 200 characters; nil for secure fields, whose values are never read.
    public var value: String?
    public var identifier: String?
    public var placeholder: String?
    public var enabled: Bool
    public var actions: [String]
    /// Global screen points, top-left origin (the AX coordinate space).
    public var frame: CGRect?
    public var isSecure: Bool
    public var isDefaultButton: Bool

    public init(id: Int, depth: Int = 0, role: String, subrole: String? = nil, label: String = "", value: String? = nil,
                identifier: String? = nil, placeholder: String? = nil, enabled: Bool = true, actions: [String] = [],
                frame: CGRect? = nil, isSecure: Bool = false, isDefaultButton: Bool = false) {
        self.id = id
        self.depth = depth
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.identifier = identifier
        self.placeholder = placeholder
        self.enabled = enabled
        self.actions = actions
        self.frame = frame
        self.isSecure = isSecure
        self.isDefaultButton = isDefaultButton
    }
}

public struct AXSnapshot: Sendable, Equatable {
    public static let maxNodes = 400
    public static let maxCharacters = 12_000
    public static let maxValueCharacters = 200

    public var appBundleID: String
    public var windowTitle: String?
    public var nodes: [AXNode]
    public var truncated: Bool

    public init(appBundleID: String, windowTitle: String?, nodes: [AXNode], truncated: Bool) {
        self.appBundleID = appBundleID
        self.windowTitle = windowTitle
        self.nodes = nodes
        self.truncated = truncated
    }

    /// The compact text form sent to the model: one line per node, capped at 12,000 characters.
    public var text: String {
        var out = "window: \(windowTitle ?? "(untitled)")\n"
        for node in nodes {
            var line = String(repeating: " ", count: min(node.depth, 12)) + "[\(node.id)] \(node.role)"
            if let sub = node.subrole, sub != node.role { line += "/\(sub)" }
            if !node.label.isEmpty { line += " \"\(node.label.prefix(120))\"" }
            if node.isSecure { line += " secure" }
            else if let v = node.value, !v.isEmpty { line += " value=\"\(v.prefix(AXSnapshot.maxValueCharacters))\"" }
            if let p = node.placeholder, !p.isEmpty { line += " placeholder=\"\(p.prefix(60))\"" }
            if !node.enabled { line += " disabled" }
            if node.isDefaultButton { line += " default" }
            if !node.actions.isEmpty { line += " actions=" + node.actions.map { $0.replacingOccurrences(of: "AX", with: "").lowercased() }.joined(separator: ",") }
            if let f = node.frame { line += " @\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height))" }
            if out.count + line.count + 1 > AXSnapshot.maxCharacters { return out + "\u{2026} [truncated]" }
            out += line + "\n"
        }
        if truncated { out += "\u{2026} [truncated at \(AXSnapshot.maxNodes) nodes]" }
        return out
    }

    /// Text currently in the window's fields, for confirmations (10A.5: "the text currently in
    /// the window's fields"). Secure fields are never included.
    public var fieldTexts: [String] {
        nodes.compactMap { node in
            guard !node.isSecure, ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(node.role),
                  let v = node.value, !v.isEmpty else { return nil }
            let name = node.label.isEmpty ? node.role.replacingOccurrences(of: "AX", with: "") : node.label
            return "\(name): \(v)"
        }
    }
}

public enum AXDriverError: Error, Sendable, Equatable {
    case notTrusted
    case notRunning(String)
    case ownProcess
    case noWindow(String)
    /// The node id is not in the app's latest snapshot.
    case staleNode(Int)
    /// The element a call was prepared (and possibly confirmed) against is gone, or its role,
    /// label, identifier or enabled state changed: nothing was done.
    case targetChanged(Int)
    case menuItemNotFound([String])
    case nothingPressable
    case failed(String)

    public var message: String {
        switch self {
        case .notTrusted: "qalm does not have Accessibility permission."
        case .notRunning(let app): "\(app) is not running. Open it with apps_open first."
        case .ownProcess: "A background task never acts on qalm's own windows."
        case .noWindow(let app): "\(app) has no matching window (minimised windows cannot be used)."
        case .staleNode(let id): "Node \(id) is not in the latest snapshot. Take a new ax_snapshot."
        case .targetChanged(let id): "The control changed (node \(id)) before it could be used; nothing was done. Take a new ax_snapshot."
        case .menuItemNotFound(let path): "No enabled menu item \(path.joined(separator: " > "))."
        case .nothingPressable: "There is no pressable element at that point."
        case .failed(let why): why
        }
    }
}

/// Information about one target before acting, for the classifier and the credential rule.
public struct AXTargetDetails: Sendable, Equatable {
    public var info: AXTargetInfo
    public var node: AXNode
    /// The element's frame within its window's frame, for the confirmation crop.
    public var windowFrame: CGRect?

    public init(info: AXTargetInfo, node: AXNode, windowFrame: CGRect? = nil) {
        self.info = info
        self.node = node
        self.windowFrame = windowFrame
    }

    /// What a confirmed action is bound to (see `AXControlFingerprint`).
    public var control: AXControlFingerprint { AXControlFingerprint(node) }
}

/// What the user saw of a control when a call was prepared or confirmed: its role, subrole,
/// identifier, label and enabled state. At execute the element is re-read; if it is gone or any
/// of these changed, the call is refused (`AXDriverError.targetChanged`) and nothing is pressed.
public struct AXControlFingerprint: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var identifier: String?
    public var label: String
    public var enabled: Bool

    public init(role: String, subrole: String? = nil, identifier: String? = nil, label: String, enabled: Bool) {
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.label = label
        self.enabled = enabled
    }

    public init(_ node: AXNode) {
        self.init(role: node.role, subrole: node.subrole, identifier: node.identifier, label: node.label, enabled: node.enabled)
    }
}

/// The tier 2 driver: an app's AX tree, read and acted on while the app stays in the background
/// (10A.3). No pointer movement, no key events, no `activate`. AX calls carry a 1 s timeout.
public protocol AXDriving: Sendable {
    func snapshot(app: String, window: String?) async throws -> AXSnapshot
    func details(app: String, node: Int) async throws -> AXTargetDetails
    /// Presses the node. With `expecting`, the element is re-read first and the press is refused
    /// with `targetChanged` when it is gone or no longer matches (nothing is pressed).
    func press(app: String, node: Int, expecting: AXControlFingerprint?) async throws
    /// Sets the node's text; `expecting` as for `press`.
    func setValue(app: String, node: Int, text: String, expecting: AXControlFingerprint?) async throws
    /// Checks that the item exists and is enabled; returns its details with `menuPath` set.
    func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails
    func pressMenu(app: String, path: [String]) async throws
    /// The pressable element at a global screen point; it gets a ref like any walked node.
    func element(app: String, at point: CGPoint) async throws -> AXTargetDetails
}

extension AXDriving {
    public func press(app: String, node: Int) async throws { try await press(app: app, node: node, expecting: nil) }
    public func setValue(app: String, node: Int, text: String) async throws {
        try await setValue(app: app, node: node, text: text, expecting: nil)
    }
}
