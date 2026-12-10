import AppKit
import SwiftUI

/// Base class for qalm' floating, non-activating panels (chat, selection popover, switcher,
/// clipboard history). It can become key (so text fields work) without activating qalm, so the
/// user's app stays frontmost. It behaves like a native window:
/// - Esc closes it whatever view has focus (unless text is being composed), and so do ⌘W and
///   the main menu's Close item, borderless or not. Content that needs Esc first (a Back step,
///   a sheet) sets `onEscape`; a subclass can override `handleEscape()`.
/// - It optionally closes when it loses key status (`closesOnResignKey`, transient pickers).
/// - Panels that follow the user (`followsSpaces`, by default the transient ones) join every
///   Space; the others stay on the Space they were opened on.
/// - It is always shown fully inside a screen's visible frame, and comes back on screen when its
///   display goes away.
/// - When the user closes it (`dismiss()`: Esc, ⌘W, Close, ✕) while it has keyboard focus, focus
///   goes back to the app the user was in. `close()` from code never moves focus.
/// - `show()` fades it in and `dismiss()` fades it out, like the command bar: a short dissolve,
///   which is also what Reduce Motion asks for. `close()` is instant.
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
        /// Centered on the screen that contains the mouse, a little above the middle.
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
        /// On screen but not in front of the user (another window has the keys, it is on another
        /// Space, or covered): bring it forward and make it key.
        case focus
        /// In front of the user and key: close it.
        case close
    }

    static let escapeKeyCode: UInt16 = 53
    /// How long display changes must settle before an off-screen panel is moved back (a wake or
    /// a dock reconnect sends several in a row).
    static let screenChangeSettle: Duration = .seconds(1)

    /// Called after the panel hides, whatever the reason (Esc, ⌘W, resign key, `close()`).
    public var onClose: (() -> Void)?
    /// Close when another window becomes key (default true).
    public var closesOnResignKey = true {
        didSet {
            guard oldValue != closesOnResignKey, followsSpacesOverride == nil else { return }
            applySpaces()
        }
    }
    /// Join every Space and follow the user (true), or stay on the Space it was opened on
    /// (false). Defaults to `closesOnResignKey`: transient pickers follow, persistent panels stay.
    /// Toasts and quiet cards that must be seen wherever the user is set it to true.
    public var followsSpaces: Bool {
        get { followsSpacesOverride ?? closesOnResignKey }
        set {
            followsSpacesOverride = newValue
            applySpaces()
        }
    }
    private var followsSpacesOverride: Bool?
    /// Close on Esc (default true). Set false if the content handles Esc itself.
    public var closesOnEscape = true
    /// Asked first when Esc reaches the panel (with `closesOnEscape` true). Return true when the
    /// content handled it (went Back, closed a sheet); false lets the panel close.
    public var onEscape: (() -> Bool)?
    /// False for a card that must be answered (an approval): ⌘W and the Close menu item then
    /// leave it on screen. Code can still `close()` it.
    public var canDismissUnanswered = true
    /// Where focus goes back to on close. A seam for tests; the default asks AppKit.
    public var focusHost: any PanelFocusHost = SystemPanelFocusHost()

    /// The app that was frontmost when the panel last became key while qalm was not active.
    private(set) var previousApp: (any PanelFocusApp)?
    private var isClosing = false
    /// Set by `dismiss()` so the close that ends the fade hands focus back.
    private var userDismissed = false
    /// True while `dismiss()` fades the panel out; it is still on screen until the fade ends.
    public private(set) var isDismissing = false
    /// Bumped by every fade and cancel, so a stale completion handler does nothing.
    private var fadeGeneration = 0
    /// Whether show and dismiss animate. Nil means "when the app's event loop runs": without it
    /// (unit tests, early launch) animations never complete, so fades are skipped and `dismiss()`
    /// closes at once. Tests of the fade set it to true.
    var animatesFades: Bool?
    private var fades: Bool { animatesFades ?? (NSApp?.isRunning ?? false) }
    private var screenChangeTask: Task<Void, Never>?

    public init(size: NSSize, resizable: Bool = false, titled: Bool = false, title: String = "") {
        var style: NSWindow.StyleMask = [.nonactivatingPanel, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        if titled { style.formUnion([.titled, .closable]) } else { style.insert(.borderless) }
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                   backing: .buffered, defer: true)
        level = .floating
        canHide = false          // hiding qalm (Cmd-H) must not take a floating panel away
        applySpaces()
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

    private func applySpaces() {
        collectionBehavior = Self.collectionBehavior(followsSpaces: followsSpaces)
    }

    /// Following panels join every Space; the others stay on their Space (and may sit beside a
    /// full-screen app).
    nonisolated static func collectionBehavior(followsSpaces: Bool) -> NSWindow.CollectionBehavior {
        followsSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
                      : [.moveToActiveSpace, .fullScreenAuxiliary]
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
        guard !isVisible else {
            makeKeyAndOrderFront(nil)   // also cancels a fade-out
            return
        }
        guard fades else {
            setAlphaNow(1)
            makeKeyAndOrderFront(nil)
            return
        }
        setAlphaNow(0)
        makeKeyAndOrderFront(nil)
        fadeGeneration += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NativeMotion.panelInDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    // Any way of bringing the panel forward stops a fade-out, so a reopen during the 0.08 s
    // fade never ends with the panel closed or see-through.
    open override func makeKeyAndOrderFront(_ sender: Any?) {
        cancelDismiss()
        super.makeKeyAndOrderFront(sender)
    }

    open override func orderFront(_ sender: Any?) {
        cancelDismiss()
        super.orderFront(sender)
    }

    open override func orderFrontRegardless() {
        cancelDismiss()
        super.orderFrontRegardless()
    }

    /// Closes the way a user closes it (Esc, ⌘W, Close, ✕, a click elsewhere): fades out in
    /// `NativeMotion.panelOutDuration`, then `close()`, handing focus back to the user's app if the
    /// panel had it. Calling it again during the fade does nothing.
    public func dismiss() {
        guard isVisible, !isDismissing else { return }
        guard fades else {
            userDismissed = true
            close()
            return
        }
        isDismissing = true
        fadeGeneration += 1
        let generation = fadeGeneration
        let duration = NativeMotion.panelOutDuration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.finishDismiss(generation) }
        })
        // If the completion handler is late or never comes (the animation was dropped), close
        // anyway shortly after the fade would have ended. Whichever runs first wins.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration) + .milliseconds(60))
            self?.finishDismiss(generation)
        }
    }

    private func finishDismiss(_ generation: Int) {
        guard isDismissing, fadeGeneration == generation else { return }
        userDismissed = true
        close()
    }

    /// Stops a fade-out in progress and keeps the panel on screen at full alpha.
    public func cancelDismiss() {
        guard isDismissing else { return }
        isDismissing = false
        fadeGeneration += 1
        setAlphaNow(1)
    }

    /// Sets alpha at once, replacing any running alpha animation.
    private func setAlphaNow(_ alpha: CGFloat) {
        if fades {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                animator().alphaValue = alpha
            }
        }
        alphaValue = alpha
    }

    /// The hotkey behavior: closes the panel only when the user is looking at it (key, on the
    /// active Space, not covered); otherwise it is brought back instead of closed.
    public func toggle(_ placement: Placement = .centeredOnMouseScreen) {
        switch Self.toggleAction(isVisible: isVisible, isKey: isKeyWindow, onActiveSpace: isOnActiveSpace,
                                 occlusionVisible: occlusionState.contains(.visible)) {
        case .show: show(placement)
        case .focus: orderFrontFading()
        case .close: dismiss()
        }
    }

    nonisolated static func toggleAction(isVisible: Bool, isKey: Bool, onActiveSpace: Bool,
                                         occlusionVisible: Bool) -> ToggleAction {
        guard isVisible else { return .show }
        return isKey && onActiveSpace && occlusionVisible ? .close : .focus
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
        let area = frame.width * frame.height
        let best = visibleFrames.max { overlap(frame, $0) < overlap(frame, $1) }
        let target: NSRect
        if let best, area > 0, overlap(frame, best) >= area / 2 {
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

    /// The piece of a panel that must stay on some screen for the user to grab it back.
    nonisolated static let reachablePiece = NSSize(width: 100, height: 40)

    /// True when no screen shows a grabbable piece of `frame` (`reachablePiece`, or the whole
    /// panel if smaller): its display is gone, so the panel must come back. A panel the user
    /// pushed partly past an edge stays where they put it.
    nonisolated static func isStranded(_ frame: NSRect, visibleFrames: [NSRect]) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        let needW = min(reachablePiece.width, frame.width)
        let needH = min(reachablePiece.height, frame.height)
        return !visibleFrames.contains { screen in
            let i = screen.intersection(frame)
            return !i.isNull && i.width >= needW && i.height >= needH
        }
    }

    nonisolated static func overlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    nonisolated static func shrunk(_ size: NSSize, to visible: NSRect) -> NSSize {
        NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }

    /// `rect` moved inside `visible`, shrunk first if it is larger.
    nonisolated static func fit(_ rect: NSRect, in visible: NSRect) -> NSRect {
        var out = rect
        out.size = shrunk(rect.size, to: visible)
        out.origin.x = min(max(out.minX, visible.minX), visible.maxX - out.width)
        out.origin.y = min(max(out.minY, visible.minY), visible.maxY - out.height)
        return out
    }

    /// Display changes arrive in bursts (wake, lid, dock): wait for them to settle, then move the
    /// panel only if its display is really gone.
    @objc private func screenParametersChanged(_ note: Notification) {
        guard isVisible else { return }
        screenChangeTask?.cancel()
        screenChangeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.screenChangeSettle)
            guard let self, !Task.isCancelled else { return }
            self.screenChangeTask = nil
            self.refitIfStranded()
        }
    }

    func refitIfStranded() {
        guard isVisible, Self.isStranded(frame, visibleFrames: NSScreen.screens.map(\.visibleFrame)) else { return }
        position(.current)
    }

    // MARK: - Ways out: Esc, ⌘W, Close, losing key

    /// What Esc does: asks `onEscape` first, then dismisses the panel. A subclass can route Esc
    /// elsewhere and call `super.handleEscape()` when it wants the default. Called only when
    /// `closesOnEscape` is true.
    open func handleEscape() {
        if let onEscape, onEscape() { return }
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

    /// Esc reaching the window through the responder chain (a text view passes it up when the
    /// event was not caught in `sendEvent`). `NSPanel`'s own version would `performClose`, so it is
    /// never called: a panel that handles Esc itself (`closesOnEscape == false`) or text being
    /// composed must not close the panel from here.
    open override func cancelOperation(_ sender: Any?) {
        if closesOnEscape, !isComposingText { handleEscape() }
    }

    /// The main menu's Close item and ⌘W. Borderless panels have no `.closable` style, so
    /// `NSWindow.performClose` would only beep; this asks the delegate and dismisses.
    open override func performClose(_ sender: Any?) {
        guard canDismissUnanswered else {
            NSSound.beep()
            return
        }
        if let delegate, delegate.windowShouldClose?(self) == false { return }
        dismiss()
    }

    private func validatesClose(_ action: Selector?) -> Bool? {
        guard action == #selector(performClose(_:)) else { return nil }
        return isVisible && canDismissUnanswered
    }

    open override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        validatesClose(menuItem.action) ?? super.validateMenuItem(menuItem)
    }

    open override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        validatesClose(item.action) ?? super.validateUserInterfaceItem(item)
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
        let byUser = userDismissed
        userDismissed = false
        defer { isClosing = false }
        screenChangeTask?.cancel()
        screenChangeTask = nil
        isDismissing = false
        fadeGeneration += 1
        let wasVisible = isVisible
        let wasKey = isKeyWindow
        let returnTo = previousApp
        previousApp = nil
        orderOut(nil)
        setAlphaNow(1)
        if wasVisible { onClose?() }
        // Only when the user closed it from inside (Esc, ⌘W, ✕): after a click elsewhere the keys
        // are already where the user wants them, and code that closes a panel (to open or switch
        // to another app) decides focus itself.
        if byUser, wasVisible, wasKey, let returnTo, !returnTo.isTerminated,
           !focusHost.hasOtherVisibleWindow(excluding: self) {
            returnTo.activate()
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

/// An app focus can be handed back to: `RunningApp` in the app, a fake in tests.
@MainActor public protocol PanelFocusApp: AnyObject {
    var isTerminated: Bool { get }
    func activate()
}

/// `NSRunningApplication` as a `PanelFocusApp`.
@MainActor public final class RunningApp: PanelFocusApp {
    public let app: NSRunningApplication
    public init(_ app: NSRunningApplication) { self.app = app }
    public var isTerminated: Bool { app.isTerminated }
    public func activate() { _ = app.activate(options: []) }
}

/// What a panel needs to know to hand focus back when it closes.
@MainActor public protocol PanelFocusHost {
    /// True when qalm is the active app.
    var isQalmActive: Bool { get }
    /// The frontmost app when it is not qalm.
    func frontmostOtherApp() -> (any PanelFocusApp)?
    /// True when another qalm window that takes the keyboard is on screen in front of the user.
    func hasOtherVisibleWindow(excluding window: NSWindow) -> Bool
}

/// The real host: AppKit and NSWorkspace.
@MainActor public struct SystemPanelFocusHost: PanelFocusHost {
    public init() {}

    public var isQalmActive: Bool { NSApp?.isActive ?? false }

    public func frontmostOtherApp() -> (any PanelFocusApp)? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current else { return nil }
        return RunningApp(app)
    }

    public func hasOtherVisibleWindow(excluding window: NSWindow) -> Bool {
        Self.takesFocus(among: NSApp?.windows ?? [], excluding: window)
    }

    /// Windows that would keep the keyboard in qalm: on screen, on the active Space, able to
    /// become key, and not toasts that become key only when clicked (`becomesKeyOnlyIfNeeded`).
    public static func takesFocus(among windows: [NSWindow], excluding window: NSWindow) -> Bool {
        windows.contains { other in
            guard other !== window, other.isVisible, other.isOnActiveSpace, other.canBecomeKey,
                  !other.isMiniaturized else { return false }
            if let panel = other as? NSPanel, panel.becomesKeyOnlyIfNeeded { return false }
            return true
        }
    }
}

public extension NSColor {
    /// sRGB colour from a 24-bit hex value; AppKit twin of `Color(hex:)`.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
