import AppKit
import ApplicationServices

/// Small typed wrappers over the AX C API. Everything runs on the main actor; each app element
/// gets a short messaging timeout so a hung app cannot stall qalm for the default 6 s.
@MainActor enum AX {
    static let fullScreenAttribute = "AXFullScreen"
    static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"

    static func application(_ pid: pid_t, timeout: Float = 1.0) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        guard let value = value(element, attribute), CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        let array = unsafeDowncast(value, to: CFArray.self) as [AnyObject]
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
        }
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        guard let value = value(element, attribute), CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let axValue = axValue(element, attribute), AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let axValue = axValue(element, attribute), AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let origin = point(element, kAXPositionAttribute), let size = size(element, kAXSizeAttribute) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else {
            return false
        }
        return settable.boolValue
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, point: CGPoint) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return set(element, attribute, value)
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, size: CGSize) -> Bool {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return false }
        return set(element, attribute, value)
    }

    @discardableResult
    static func perform(_ element: AXUIElement, _ action: String) -> Bool {
        AXUIElementPerformAction(element, action as CFString) == .success
    }

    /// Closes a window the way its close button does: `AXPress` on `AXCloseButton` (switcher ⌘W,
    /// on the user's key press only). False when the window has no close button.
    @discardableResult
    static func pressCloseButton(of window: AXUIElement) -> Bool {
        guard let button = element(window, kAXCloseButtonAttribute) else { return false }
        return perform(button, kAXPressAction)
    }

    /// Minimises or restores a window (`AXMinimized`; switcher ⌘M).
    @discardableResult
    static func setMinimized(_ window: AXUIElement, _ minimized: Bool) -> Bool {
        set(window, kAXMinimizedAttribute, minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Makes a window its app's main window and raises it, without activating any app (snap
    /// picker Tab: the next window of the target app becomes the one the keys act on).
    static func focusWithinApp(_ window: AXUIElement) {
        set(window, kAXMainAttribute, kCFBooleanTrue)
        perform(window, kAXRaiseAction)
    }

    private static func axValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }
}

/// A window of another app, reached through Accessibility.
@MainActor final class AXWindow: SnappableWindow {
    let element: AXUIElement
    let pid: pid_t
    private let app: AXUIElement

    init(element: AXUIElement, pid: pid_t, app: AXUIElement) {
        self.element = element
        self.pid = pid
        self.app = app
    }

    func frame() -> CGRect? { AX.frame(element) }

    var isFullScreen: Bool { AX.bool(element, AX.fullScreenAttribute) ?? false }
    var canSetPosition: Bool { AX.isSettable(element, kAXPositionAttribute) }
    var canSetSize: Bool { AX.isSettable(element, kAXSizeAttribute) }

    func setPosition(_ origin: CGPoint) -> Bool { AX.set(element, kAXPositionAttribute, point: origin) }
    func setSize(_ size: CGSize) -> Bool { AX.set(element, kAXSizeAttribute, size: size) }

    func isSameWindow(as other: any SnappableWindow) -> Bool {
        guard let other = other as? AXWindow else { return false }
        return CFEqual(element, other.element)
    }

    /// Apps with `AXEnhancedUserInterface` on (set by assistive tools) animate AX frame changes,
    /// which makes the read-back unreliable. Turn it off for the move and restore it at once.
    func performFrameChanges(_ changes: () -> Void) {
        let enhanced = AX.bool(app, AX.enhancedUserInterfaceAttribute) ?? false
        if enhanced { AX.set(app, AX.enhancedUserInterfaceAttribute, kCFBooleanFalse) }
        changes()
        if enhanced { AX.set(app, AX.enhancedUserInterfaceAttribute, kCFBooleanTrue) }
    }
}

/// The focused window of the frontmost app, or of a named app.
@MainActor final class LiveWindowProvider: WindowProviding {
    func focusedWindow() -> (any SnappableWindow)? { focusedWindow(of: nil) }

    func focusedWindow(of pid: pid_t?) -> (any SnappableWindow)? {
        guard let pid = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AX.application(pid)
        guard var window = AX.element(app, kAXFocusedWindowAttribute) else { return nil }
        // A focused sheet or drawer moves with its parent; act on the parent window.
        var hops = 0
        while let role = AX.string(window, kAXRoleAttribute), role != kAXWindowRole, hops < 4,
              let parent = AX.element(window, kAXParentAttribute) {
            window = parent
            hops += 1
        }
        return AXWindow(element: window, pid: pid, app: app)
    }
}

@MainActor final class LiveScreenProvider: ScreenProviding {
    var screens: [ScreenInfo] {
        NSScreen.screens.map {
            ScreenInfo(frame: $0.frame, visibleFrame: $0.visibleFrame, isBuiltIn: Self.isBuiltIn($0))
        }
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return false
        }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }
}
