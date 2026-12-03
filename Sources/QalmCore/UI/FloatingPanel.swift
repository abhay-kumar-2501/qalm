import AppKit
import SwiftUI

/// Base class for qalm' floating, non-activating panels (chat, selection popover, switcher,
/// clipboard history). It can become key (so text fields work) without activating qalm, so the
/// user's app stays frontmost. It behaves like a native window:
/// - Esc closes it whatever view has focus (unless text is being composed), and so do ⌘W and
///   the main menu's Close item, borderless or not. Subclasses can reroute Esc with `handleEscape()`.
/// - It optionally closes when it loses key status (`closesOnResignKey`, transient pickers).
/// - Persistent panels (`closesOnResignKey == false`) stay on the Space they were opened on;
///   transient ones join every Space.
/// - It is always shown fully inside a screen's visible frame, also after displays change.
/// - Closing it while it has keyboard focus hands focus back to the app the user was in.
/// - `show()` fades it in and the user's ways out (`dismiss()`) fade it out, like the command bar:
///   a short dissolve, which is also what Reduce Motion asks for. `close()` is instant.
///
/// Usage:
/// ```swift
/// let panel = FloatingPanel(size: NSSize(width: 480, height: 360), resizable: true, title: "Chat")
/// panel.setContent(MyView(model: model))
/// panel.onClose = { [weak self] in self?.panelClosed() }
/// panel.show(.nearMouse)
/// ```
/// Closing hides the panel (`orderOut`); it does not release it. Call `setContent(nil as EmptyView?)`
/// or drop the panel to free the SwiftUI tree when it will not be shown again soon.
@MainActor open class FloatingPanel: NSPanel {
    public enum Placement {
        /// Centred on the screen that contains the mouse, a little above the middle.
        case centeredOnMouseScreen
        /// Top-left corner just below and right of the mouse, kept on screen.
        case nearMouse
        /// Keep the current frame (moved and shrunk only as far as needed to be fully on screen).
        case current
    }

    /// What `toggle()` does in a given state.
    public enum ToggleAction: Equatable, Sendable {
        /// Hidden: position and show it.
        case show
        /// On screen but another window has the keys: bring it forward and make it key.
        case focus
        /// On screen and key: close it.
        case close
    }

    static let escapeKeyCode: UInt16 = 53

    /// Called after the panel hides, whatever the reason (Esc, ⌘W, resign key, `close()`).
    public var onClose: (() -> Void)?
    /// Close when another window becomes key (default true). Transient panels (true) join every
    /// Space; persistent ones (false) stay on the Space they were opened on.
    public var closesOnResignKey = true {
        didSet {
            guard oldValue != closesOnResignKey else { return }
            collectionBehavior = Self.collectionBehavior(persistent: !closesOnResignKey)
        }
    }
    /// Close on Esc (default true). Set false if the content handles Esc itself.
    public var closesOnEscape = true
    /// Where focus goes back to on close. A seam for tests; the default asks AppKit.
    public var focusHost: any PanelFocusHost = SystemPanelFocusHost()

    /// The app that was frontmost when the panel last became key while qalm was not active.
    private(set) var previousApp: (any PanelFocusApp)?
    private var isClosing = false
    /// True while `dismiss()` fades the panel out; it is still on screen until the fade ends.
    public private(set) var isDismissing = false
    private var dismissTask: Task<Void, Never>?
    private var fadeInTask: Task<Void, Never>?

    public init(size: NSSize, resizable: Bool = false, titled: Bool = false, title: String = "") {
        var style: NSWindow.StyleMask = [.nonactivatingPanel, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        if titled { style.formUnion([.titled, .closable]) } else { style.insert(.borderless) }
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                   backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = Self.collectionBehavior(persistent: false)
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
        self.title = title
        syncTitle()
        // Selector-based: AppKit drops it when the panel goes away, so nothing leaks per panel.
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
    }

    /// Persistent panels stay on their Space (and may sit beside a full-screen app); transient
    /// pickers follow the user to every Space.
    nonisolated static func collectionBehavior(persistent: Bool) -> NSWindow.CollectionBehavior {
        persistent ? [.moveToActiveSpace, .fullScreenAuxiliary]
                   : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    open override var canBecomeKey: Bool { true }
    open override var canBecomeMain: Bool { false }

    /// The window title. VoiceOver announces it; a titled panel also shows it in the title bar.
    open override var title: String {
        didSet { syncTitle() }
    }

    private func syncTitle() {
        titleVisibility = styleMask.contains(.titled) && !title.isEmpty ? .visible : .hidden
        setAccessibilityTitle(title.isEmpty ? nil : title)
    }

    /// Hosts a SwiftUI view on the panel background: Liquid Glass on macOS 26 (the `.popover`
    /// material before) at the standard panel radius, no tint and no custom edge. The window's
    /// own shadow is re-shaped to the rounded corners (`invalidateShadow`).
    public func setContent<Content: View>(_ view: Content?) {
        guard let view else {
            contentView = nil
            hostingView = nil
            return
        }
        appearance = nil
        let host = NSHostingView(rootView: view)
        contentView = GlassBackground.make(containing: host)
        hostingView = host
        invalidateShadow()
    }

    /// The SwiftUI host set by `setContent(_:)`, inside the glass background.
    public private(set) var hostingView: NSView?

    // MARK: - Showing and placement

    /// Positions, shows and makes the panel key without activating qalm, fading it in.
    public func show(_ placement: Placement = .centeredOnMouseScreen) {
        position(placement)
        orderFrontFading()
    }

    /// Makes the panel key and fades it in (alpha 0 → 1 in `NativeMotion.panelInDuration`) when
    /// it was hidden; a panel already on screen (or fading out) just comes forward at full alpha.
    public func orderFrontFading() {
        let wasHidden = !isVisible
        cancelDismiss()
        guard wasHidden else {
            makeKeyAndOrderFront(nil)
            return
        }
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        let duration = NativeMotion.panelInDuration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
        // Make sure it ends opaque even if the animation was cut short.
        fadeInTask?.cancel()
        fadeInTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled, !self.isDismissing, self.isVisible else { return }
            self.alphaValue = 1
        }
    }

    /// Closes the way a user closes it (Esc, ⌘W, ✕, a click elsewhere): fades out in
    /// `NativeMotion.panelOutDuration`, then `close()`. Calling it again during the fade does nothing.
    public func dismiss() {
        guard isVisible, !isDismissing else { return }
        isDismissing = true
        fadeInTask?.cancel()
        let duration = NativeMotion.panelOutDuration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = 0
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled, self.isDismissing else { return }
            self.close()
        }
    }

    /// Stops a fade-out in progress and keeps the panel on screen at full alpha.
    public func cancelDismiss() {
        guard isDismissing else { return }
        isDismissing = false
        dismissTask?.cancel()
        dismissTask = nil
        alphaValue = 1
    }

    /// The hotkey behaviour: closes the panel only when it is on screen *and* key; a panel that
    /// is on screen behind another window is brought back instead of closed.
    public func toggle(_ placement: Placement = .centeredOnMouseScreen) {
        switch Self.toggleAction(isVisible: isVisible, isKey: isKeyWindow) {
        case .show: show(placement)
        case .focus: orderFrontFading()
        case .close: close()
        }
    }

    nonisolated static func toggleAction(isVisible: Bool, isKey: Bool) -> ToggleAction {
        guard isVisible else { return .show }
        return isKey ? .close : .focus
    }

    public func position(_ placement: Placement) {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let mouseScreen = screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = mouseScreen?.visibleFrame else { return }
        let target: NSRect
        switch placement {
        case .current:
            target = Self.fitted(frame, visibleFrames: screens.map(\.visibleFrame), fallback: visible)
        case .centeredOnMouseScreen:
            var r = frame
            r.size = Self.shrunk(r.size, to: visible)
            r.origin.x = visible.midX - r.width / 2
            r.origin.y = visible.minY + visible.height * 0.62 - r.height / 2
            target = Self.fit(r, in: visible)
        case .nearMouse:
            var r = frame
            r.size = Self.shrunk(r.size, to: visible)
            r.origin.x = mouse.x + 8
            r.origin.y = mouse.y - 8 - r.height
            target = Self.fit(r, in: visible)
        }
        if target.size != frame.size {
            setFrame(target, display: isVisible)
        } else if target.origin != frame.origin {
            setFrameOrigin(target.origin)
        }
    }

    /// `frame` moved (and shrunk if it is larger) so it lies fully inside the visible frame of
    /// the screen it overlaps most. When less than half of it is on any screen (a display was
    /// unplugged, or the saved frame is from another setup) it goes to `fallback`, the screen
    /// with the mouse, instead.
    nonisolated static func fitted(_ frame: NSRect, visibleFrames: [NSRect], fallback: NSRect?) -> NSRect {
        func overlap(_ s: NSRect) -> CGFloat {
            let i = s.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }
        let area = frame.width * frame.height
        let best = visibleFrames.max { overlap($0) < overlap($1) }
        let target: NSRect
        if let best, area > 0, overlap(best) >= area / 2 {
            target = best
        } else if let fallback {
            target = fallback
        } else if let best {
            target = best
        } else {
            return frame
        }
        var out = frame
        out.size = shrunk(frame.size, to: target)
        return fit(out, in: target)
    }

    nonisolated static func shrunk(_ size: NSSize, to visible: NSRect) -> NSSize {
        NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }

    /// `rect` moved inside `visible` (it must already fit).
    nonisolated static func fit(_ rect: NSRect, in visible: NSRect) -> NSRect {
        var out = rect
        out.size = shrunk(rect.size, to: visible)
        out.origin.x = min(max(out.minX, visible.minX), visible.maxX - out.width)
        out.origin.y = min(max(out.minY, visible.minY), visible.maxY - out.height)
        return out
    }

    @objc private func screenParametersChanged(_ note: Notification) {
        guard isVisible else { return }
        position(.current)
    }

    // MARK: - Ways out: Esc, ⌘W, Close, losing key

    /// What Esc does. The default dismisses the panel; a subclass can route Esc elsewhere (a
    /// sheet, a filter, a model) and call `super.handleEscape()` when it wants to close.
    /// Called only when `closesOnEscape` is true.
    open func handleEscape() {
        dismiss()
    }

    open override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if isEscape(event), closesOnEscape, !isComposingText {
                handleEscape()
                return
            }
            if Self.isCloseShortcut(event) {
                performClose(nil)
                return
            }
        }
        super.sendEvent(event)
    }

    /// ⌘W closes the panel, after the content had its chance at the shortcut.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard Self.isCloseShortcut(event) else { return false }
        performClose(nil)
        return true
    }

    /// Esc reaching the window through the responder chain (the old path; still works).
    open override func cancelOperation(_ sender: Any?) {
        if closesOnEscape { handleEscape() } else { super.cancelOperation(sender) }
    }

    /// The main menu's Close item and ⌘W. Borderless panels have no `.closable` style, so
    /// `NSWindow.performClose` would only beep; this asks the delegate and dismisses.
    open override func performClose(_ sender: Any?) {
        if let delegate, delegate.windowShouldClose?(self) == false { return }
        dismiss()
    }

    open override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performClose(_:)) { return isVisible }
        return super.validateUserInterfaceItem(item)
    }

    open override func becomeKey() {
        super.becomeKey()
        // Remember where the keys were, to hand them back on close. When qalm itself is active
        // (a settings window opened this panel), AppKit restores focus on its own.
        previousApp = focusHost.isQalmActive ? nil : focusHost.frontmostOtherApp()
    }

    open override func resignKey() {
        super.resignKey()
        if closesOnResignKey, isVisible, !isClosing { dismiss() }
    }

    open override func close() {
        guard !isClosing else { return }
        isClosing = true
        defer { isClosing = false }
        isDismissing = false
        dismissTask?.cancel()
        dismissTask = nil
        fadeInTask?.cancel()
        fadeInTask = nil
        let wasVisible = isVisible
        let wasKey = isKeyWindow
        let returnTo = previousApp
        previousApp = nil
        orderOut(nil)
        alphaValue = 1
        if wasVisible { onClose?() }
        // Only when the user closed it from inside (Esc, ⌘W, ✕): after a click elsewhere the
        // keys are already where the user wants them, and taking them back would steal focus.
        if wasVisible, wasKey, let returnTo, !returnTo.isTerminated,
           !focusHost.hasOtherVisibleWindow(excluding: self) {
            _ = returnTo.activate()
        }
    }

    private func isEscape(_ event: NSEvent) -> Bool {
        event.keyCode == Self.escapeKeyCode
            && event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    }

    /// True while an input method has marked (uncommitted) text: Esc then cancels the
    /// composition, not the panel.
    private var isComposingText: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() ?? false
    }

    nonisolated static func isCloseShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return mods == [.command] && event.charactersIgnoringModifiers?.lowercased() == "w"
    }
}

// MARK: - Returning focus

/// An app focus can be handed back to; `NSRunningApplication` in the app, a fake in tests.
public protocol PanelFocusApp: AnyObject {
    var isTerminated: Bool { get }
    @discardableResult func activate() -> Bool
}

extension NSRunningApplication: PanelFocusApp {}

/// What a panel needs to know to hand focus back when it closes.
@MainActor public protocol PanelFocusHost {
    /// True when qalm is the active app.
    var isQalmActive: Bool { get }
    /// The frontmost app when it is not qalm.
    func frontmostOtherApp() -> (any PanelFocusApp)?
    /// True when another qalm window that takes the keyboard is still on screen.
    func hasOtherVisibleWindow(excluding window: NSWindow) -> Bool
}

/// The real host: AppKit and NSWorkspace.
@MainActor public struct SystemPanelFocusHost: PanelFocusHost {
    public init() {}

    public var isQalmActive: Bool { NSApp?.isActive ?? false }

    public func frontmostOtherApp() -> (any PanelFocusApp)? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current else { return nil }
        return app
    }

    public func hasOtherVisibleWindow(excluding window: NSWindow) -> Bool {
        (NSApp?.windows ?? []).contains { $0 !== window && $0.isVisible && $0.canBecomeKey && !$0.isMiniaturized }
    }
}

public extension NSColor {
    /// sRGB colour from a 24-bit hex value; AppKit twin of `Color(hex:)`.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
