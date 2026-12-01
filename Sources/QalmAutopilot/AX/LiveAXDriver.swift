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
    /// Node ids of each app's latest snapshot. Valid for that snapshot only.
    private var nodesByApp: [String: [Int: AXUIElement]] = [:]
    private var nextID: [String: Int] = [:]
    private let isTrusted: @Sendable () -> Bool

    public init(isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }) {
        self.isTrusted = isTrusted
    }

    // MARK: AXDriving

    public func snapshot(app: String, window: String?) async throws -> AXSnapshot {
        let appElement = try applicationElement(app)
        let win = try findWindow(appElement, app: app, title: window)
        var map: [Int: AXUIElement] = [:]
        var nodes: [AXNode] = []
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var truncated = false
        var characters = 0
        let defaultButton = element(win, kAXDefaultButtonAttribute)
        while !queue.isEmpty {
            try Task.checkCancellation()
            let (element, depth) = queue.removeFirst()
            if nodes.count >= AXSnapshot.maxNodes || characters >= AXSnapshot.maxCharacters { truncated = true; break }
            let id = nodes.count + 1
            let node = describe(element, id: id, depth: depth, defaultButton: defaultButton)
            map[id] = element
            nodes.append(node)
            characters += node.label.count + (node.value?.count ?? 0) + 40
            for child in children(element) { queue.append((child, depth + 1)) }
        }
        nodesByApp[app] = map
        nextID[app] = nodes.count + 1
        return AXSnapshot(appBundleID: app, windowTitle: string(win, kAXTitleAttribute), nodes: nodes, truncated: truncated)
    }

    public func details(app: String, node: Int) async throws -> AXTargetDetails {
        _ = try applicationElement(app)
        guard let element = nodesByApp[app]?[node] else { throw AXDriverError.staleNode(node) }
        return targetDetails(element, app: app, id: node)
    }

    public func press(app: String, node: Int) async throws {
        _ = try applicationElement(app)
        guard let element = nodesByApp[app]?[node] else { throw AXDriverError.staleNode(node) }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard result == .success else { throw AXDriverError.failed("The press failed (AX error \(result.rawValue)).") }
    }

    public func setValue(app: String, node: Int, text: String) async throws {
        _ = try applicationElement(app)
        guard let element = nodesByApp[app]?[node] else { throw AXDriverError.staleNode(node) }
        // The credential rule is enforced before this is called; re-check the secure subrole here
        // so no path can type into a secure field.
        let subrole = string(element, kAXSubroleAttribute)
        let role = string(element, kAXRoleAttribute)
        if subrole == kAXSecureTextFieldSubrole as String || role == "AXSecureTextField" {
            throw AXDriverError.failed("Autopilot never types into a secure field.")
        }
        let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString)
        guard result == .success else { throw AXDriverError.failed("Setting the value failed (AX error \(result.rawValue)).") }
    }

    public func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails {
        let appElement = try applicationElement(app)
        let item = try menuItem(appElement, path: path)
        var details = targetDetails(item, app: app, id: 0)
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
        let id = nextID[app] ?? 1
        nextID[app] = id + 1
        nodesByApp[app, default: [:]][id] = element
        return targetDetails(element, app: app, id: id)
    }

    // MARK: Helpers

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

    private func targetDetails(_ element: AXUIElement, app: String, id: Int) -> AXTargetDetails {
        let window = self.element(element, kAXWindowAttribute)
        let defaultButton = window.flatMap { self.element($0, kAXDefaultButtonAttribute) }
        let node = describe(element, id: id, depth: 0, defaultButton: defaultButton)
        let info = AXTargetInfo(appBundleID: app, role: node.role, subrole: node.subrole, label: node.label,
                                identifier: node.identifier, windowTitle: window.flatMap { string($0, kAXTitleAttribute) },
                                isDefaultButton: node.isDefaultButton)
        let windowFrame = window.flatMap(frame)
        return AXTargetDetails(info: info, node: node, windowFrame: windowFrame)
    }

    private func describe(_ element: AXUIElement, id: Int, depth: Int, defaultButton: AXUIElement?) -> AXNode {
        let role = string(element, kAXRoleAttribute) ?? "AXUnknown"
        let subrole = string(element, kAXSubroleAttribute)
        let isSecure = subrole == kAXSecureTextFieldSubrole as String || role == "AXSecureTextField"
        var label = ""
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel", kAXHelpAttribute] {
            if let s = string(element, name), !s.isEmpty { label = s; break }
        }
        var value: String?
        if !isSecure, let v = stringValue(element) { value = String(v.prefix(AXSnapshot.maxValueCharacters)) }
        return AXNode(id: id, depth: depth, role: role, subrole: subrole, label: label, value: value,
                      identifier: string(element, kAXIdentifierAttribute),
                      placeholder: string(element, kAXPlaceholderValueAttribute),
                      enabled: bool(element, kAXEnabledAttribute) ?? true, actions: actions(element),
                      frame: frame(element), isSecure: isSecure,
                      isDefaultButton: defaultButton.map { CFEqual($0, element) } ?? false)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }
    private func bool(_ element: AXUIElement, _ name: String) -> Bool? { (attribute(element, name) as? NSNumber)?.boolValue }

    private func stringValue(_ element: AXUIElement) -> String? {
        guard let v = attribute(element, kAXValueAttribute) else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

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
