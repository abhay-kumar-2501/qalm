import AppKit
import ApplicationServices
import Foundation

/// The live tier 2 driver over the Accessibility API. The only file in the Autopilot targets
/// that performs AX actions or sets AX values (spec 13 isolation rule).
///
/// It never activates, raises, moves or resizes a window and posts no events: actions are
/// `AXPress` and `AXValue` on elements of a background app. Every element gets a 1 s messaging
/// timeout, so a hung app cannot hold Stop up.
public actor LiveAXDriver: AXDriving {
    /// Each app's refs. Refs come from a counter no walk resets and are never reused; a walk
    /// (including the confirmation and verification reads) only adds refs, so a call prepared
    /// against a ref executes against the same element or not at all.
    private var refsByApp: [String: AXRefSession<AXUIElement>] = [:]
    private let isTrusted: @Sendable () -> Bool
    private let source = LiveAXSource()

    public init(isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }) {
        self.isTrusted = isTrusted
    }

    // MARK: AXDriving

    public func snapshot(app: String, window: String?) async throws -> AXSnapshot {
        let appElement = try applicationElement(app)
        let win = try findWindow(appElement, app: app, title: window)
        let defaultButton = element(win, kAXDefaultButtonAttribute)
        var refs = refsByApp[app] ?? AXRefSession()
        defer { refsByApp[app] = refs }
        let (nodes, truncated) = try refs.walk(root: win, source: source, defaultButton: defaultButton,
                                               checkCancellation: { try Task.checkCancellation() })
        return AXSnapshot(appBundleID: app, windowTitle: string(win, kAXTitleAttribute), nodes: nodes, truncated: truncated)
    }

    public func details(app: String, node: Int) async throws -> AXTargetDetails {
        _ = try applicationElement(app)
        let element = try resolve(app: app, node: node, expecting: nil)
        // A ref whose element was destroyed is stale, whatever a walk saw earlier.
        guard let read = source.read(element) else { throw AXDriverError.staleNode(node) }
        return targetDetails(element, app: app, id: node, attributes: read.attributes)
    }

    public func press(app: String, node: Int, expecting: AXControlFingerprint?) async throws {
        _ = try applicationElement(app)
        let element = try resolve(app: app, node: node, expecting: expecting)
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard result == .success else { throw AXDriverError.failed("The press failed (AX error \(result.rawValue)).") }
    }

    public func setValue(app: String, node: Int, text: String, expecting: AXControlFingerprint?) async throws {
        _ = try applicationElement(app)
        let element = try resolve(app: app, node: node, expecting: expecting)
        // The credential rule is enforced before this is called; re-check the secure subrole here
        // so no path can type into a secure field.
        let subrole = string(element, kAXSubroleAttribute)
        let role = string(element, kAXRoleAttribute)
        if subrole == kAXSecureTextFieldSubrole as String || role == "AXSecureTextField" {
            throw AXDriverError.failed("A background task never types into a secure field.")
        }
        let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString)
        guard result == .success else { throw AXDriverError.failed("Setting the value failed (AX error \(result.rawValue)).") }
    }

    public func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails {
        let appElement = try applicationElement(app)
        let item = try menuItem(appElement, path: path)
        let attributes = source.read(item)?.attributes ?? AXNodeAttributes(role: "AXMenuItem", enabled: false)
        var details = targetDetails(item, app: app, id: 0, attributes: attributes)
        details.info.menuPath = path
        return details
    }

    public func pressMenu(app: String, path: [String]) async throws {
        let appElement = try applicationElement(app)
        let item = try menuItem(appElement, path: path)
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard result == .success else { throw AXDriverError.failed("The menu item could not be chosen (AX error \(result.rawValue)).") }
    }

    public func element(app: String, at point: CGPoint) async throws -> AXTargetDetails {
        let appElement = try applicationElement(app)
        var found: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &found)
        guard result == .success, var element = found else { throw AXDriverError.nothingPressable }
        // Walk up to the nearest pressable ancestor (a label inside a button).
        var hops = 0
        while !actions(element).contains(kAXPressAction as String), hops < 4, let parent = self.element(element, kAXParentAttribute) {
            element = parent
            hops += 1
        }
        guard actions(element).contains(kAXPressAction as String) else { throw AXDriverError.nothingPressable }
        guard pid(of: element) == pid(of: appElement) else { throw AXDriverError.nothingPressable }
        guard let read = source.read(element) else { throw AXDriverError.nothingPressable }
        var refs = refsByApp[app] ?? AXRefSession()
        let id = refs.ref(for: element, attributes: read.attributes, path: ancestorRoles(element), source: source)
        refsByApp[app] = refs
        return targetDetails(element, app: app, id: id, attributes: read.attributes)
    }

    // MARK: Helpers

    private func resolve(app: String, node: Int, expecting: AXControlFingerprint?) throws -> AXUIElement {
        guard let refs = refsByApp[app] else {
            throw expecting == nil ? AXDriverError.staleNode(node) : AXDriverError.targetChanged(node)
        }
        return try refs.resolve(node, expecting: expecting, source: source)
    }

    /// The roles from the element's window down to its parent: the same path a walk from that
    /// window gives, so an element found by point keeps the ref a walk gave it.
    private func ancestorRoles(_ element: AXUIElement) -> [String] {
        var roles: [String] = []
        var current = element
        for _ in 0..<64 {
            guard let parent = self.element(current, kAXParentAttribute) else { return [] }
            let role = string(parent, kAXRoleAttribute) ?? "AXUnknown"
            roles.append(role)
            if role == kAXWindowRole as String { return roles.reversed() }
            current = parent
        }
        return []
    }

    private func applicationElement(_ bundleID: String) throws -> AXUIElement {
        guard isTrusted() else { throw AXDriverError.notTrusted }
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            throw AXDriverError.notRunning(bundleID)
        }
        guard running.processIdentifier != ProcessInfo.processInfo.processIdentifier else { throw AXDriverError.ownProcess }
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1.0)
        return element
    }

    private func findWindow(_ app: AXUIElement, app bundleID: String, title: String?) throws -> AXUIElement {
        let windows = elements(app, kAXWindowsAttribute).filter { bool($0, kAXMinimizedAttribute) != true }
        if let title, !title.isEmpty {
            if let match = windows.first(where: { (string($0, kAXTitleAttribute) ?? "").localizedCaseInsensitiveContains(title) }) {
                return match
            }
            throw AXDriverError.noWindow(bundleID)
        }
        if let focused = element(app, kAXFocusedWindowAttribute), bool(focused, kAXMinimizedAttribute) != true { return focused }
        if let main = element(app, kAXMainWindowAttribute), bool(main, kAXMinimizedAttribute) != true { return main }
        guard let first = windows.first else { throw AXDriverError.noWindow(bundleID) }
        return first
    }

    private func menuItem(_ app: AXUIElement, path: [String]) throws -> AXUIElement {
        guard !path.isEmpty, let bar = element(app, kAXMenuBarAttribute) else { throw AXDriverError.menuItemNotFound(path) }
        var container = bar
        var current: AXUIElement?
        for (index, title) in path.enumerated() {
            var candidates = children(container)
            // A menu bar item or menu item holds its items in a child AXMenu.
            if index > 0, let menu = candidates.first(where: { string($0, kAXRoleAttribute) == kAXMenuRole as String }) {
                candidates = children(menu)
            }
            let wanted = AXClassifier.normalise(AXClassifier.stripEllipsis(title))
            guard let match = candidates.first(where: {
                AXClassifier.normalise(AXClassifier.stripEllipsis(string($0, kAXTitleAttribute) ?? "")) == wanted
            }) else { throw AXDriverError.menuItemNotFound(path) }
            current = match
            container = match
        }
        guard let item = current, bool(item, kAXEnabledAttribute) != false else { throw AXDriverError.menuItemNotFound(path) }
        return item
    }

    private func targetDetails(_ element: AXUIElement, app: String, id: Int, attributes: AXNodeAttributes) -> AXTargetDetails {
        let window = self.element(element, kAXWindowAttribute)
        let defaultButton = window.flatMap { self.element($0, kAXDefaultButtonAttribute) }
        let node = AXNode(id: id, depth: 0, attributes: attributes,
                          isDefaultButton: defaultButton.map { CFEqual($0, element) } ?? false)
        let info = AXTargetInfo(appBundleID: app, role: node.role, subrole: node.subrole, label: node.label,
                                identifier: node.identifier, windowTitle: window.flatMap { string($0, kAXTitleAttribute) },
                                isDefaultButton: node.isDefaultButton, container: enclosingSheet(of: element))
        let windowFrame = window.flatMap(frame)
        return AXTargetDetails(info: info, node: node, windowFrame: windowFrame)
    }

    /// The nearest sheet or dialog above `element` (at most 12 parents up).
    private func enclosingSheet(of element: AXUIElement) -> AXContainer? {
        var current = element
        for _ in 0..<12 {
            guard let parent = self.element(current, kAXParentAttribute) else { return nil }
            let role = string(parent, kAXRoleAttribute) ?? ""
            let subrole = string(parent, kAXSubroleAttribute) ?? ""
            let isDialog = role == (kAXWindowRole as String) && (subrole == "AXDialog" || subrole == "AXSystemDialog")
            if role == (kAXSheetRole as String) || isDialog {
                let title = string(parent, kAXTitleAttribute) ?? ""
                let description = string(parent, kAXDescriptionAttribute) ?? ""
                let identifier = string(parent, kAXIdentifierAttribute)
                let label = title.isEmpty ? description : title
                let kind = role == (kAXSheetRole as String) ? "AXSheet" : "AXDialog"
                return AXContainer(role: kind, label: label, identifier: identifier, subrole: subrole.isEmpty ? nil : subrole)
            }
            current = parent
        }
        return nil
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }
    private func bool(_ element: AXUIElement, _ name: String) -> Bool? { (attribute(element, name) as? NSNumber)?.boolValue }

    private func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attribute(element, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let array = attribute(element, name) as? [AnyObject] else { return [] }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] { elements(element, kAXChildrenAttribute) }

    private func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }
}

/// Reads for walks and checks: one batched attribute read per element
/// (`AXUIElementCopyMultipleAttributeValues`), then the value (never for secure fields) and the
/// action names. Three round trips a node instead of eleven to fourteen. Reads only.
struct LiveAXSource: AXTreeSource {
    private static let names: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel", kAXHelpAttribute,
        kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXChildrenAttribute,
    ]

    func read(_ element: AXUIElement) -> (attributes: AXNodeAttributes, children: [AXUIElement])? {
        var raw: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, Self.names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        guard result == .success, let values = raw as? [AnyObject], values.count == Self.names.count else { return nil }
        func value(_ i: Int) -> AnyObject? {
            let v = values[i]
            // A missing attribute comes back as an AXValue holding its error.
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            if v is NSNull { return nil }
            return v
        }
        func string(_ i: Int) -> String? { value(i) as? String }
        // An element whose role cannot be read is gone (or never answers): treat it as gone.
        guard let role = string(0) else { return nil }
        let label = [2, 3, 4, 5].lazy.compactMap { string($0) }.first { !$0.isEmpty } ?? ""
        var frame: CGRect?
        if let p = value(9), let s = value(10), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() {
            var point = CGPoint.zero
            var size = CGSize.zero
            if AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) {
                frame = CGRect(origin: point, size: size)
            }
        }
        let children: [AXUIElement] = (value(11) as? [AnyObject] ?? []).compactMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
        }
        var attributes = AXNodeAttributes(role: role, subrole: string(1), label: label, identifier: string(6),
                                          placeholder: string(7), enabled: (value(8) as? NSNumber)?.boolValue ?? true,
                                          frame: frame)
        if !attributes.isSecure { attributes.value = stringValue(element) }
        attributes.actions = actions(element)
        return (attributes, children)
    }

    func isSame(_ a: AXUIElement, _ b: AXUIElement) -> Bool { CFEqual(a, b) }
    func hashValue(of element: AXUIElement) -> Int { Int(bitPattern: UInt(CFHash(element))) }

    private func stringValue(_ element: AXUIElement) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v) == .success, let v else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }
}
