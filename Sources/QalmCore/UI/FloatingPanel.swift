import AppKit
import SwiftUI

/// Base class for qalm' floating, non-activating panels (chat, selection popover, switcher,
/// clipboard history). It can become key (so text fields work) without activating qalm, so the
/// user's app stays frontmost. Esc closes it; it optionally closes when it loses key status.
///
/// Usage:
/// ```swift
/// let panel = FloatingPanel(size: NSSize(width: 480, height: 360), resizable: true)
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
        /// Keep the current frame.
        case current
    }

    /// Called after the panel hides, whatever the reason (Esc, resign key, `close()`).
    public var onClose: (() -> Void)?
    /// Close when another window becomes key (default true).
    public var closesOnResignKey = true
    /// Close on Esc (default true). Set false if the content handles Esc itself.
    public var closesOnEscape = true

    private var resignObserver: (any NSObjectProtocol)?

    public init(size: NSSize, resizable: Bool = false, titled: Bool = false) {
        var style: NSWindow.StyleMask = [.nonactivatingPanel, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        if titled { style.formUnion([.titled, .closable]) } else { style.insert(.borderless) }
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                   backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: self, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.closesOnResignKey, self.isVisible else { return }
                self.close()
            }
        }
    }

    open override var canBecomeKey: Bool { true }
    open override var canBecomeMain: Bool { false }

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

    /// Positions, shows and makes the panel key without activating qalm.
    public func show(_ placement: Placement = .centeredOnMouseScreen) {
        position(placement)
        makeKeyAndOrderFront(nil)
    }

    public func position(_ placement: Placement) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var origin = frame.origin
        switch placement {
        case .current:
            return
        case .centeredOnMouseScreen:
            origin.x = visible.midX - frame.width / 2
            origin.y = visible.minY + visible.height * 0.62 - frame.height / 2
        case .nearMouse:
            origin.x = mouse.x + 8
            origin.y = mouse.y - 8 - frame.height
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - frame.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - frame.height)
        setFrameOrigin(origin)
    }

    open override func cancelOperation(_ sender: Any?) {
        if closesOnEscape { close() } else { super.cancelOperation(sender) }
    }

    open override func close() {
        let wasVisible = isVisible
        orderOut(nil)
        if wasVisible { onClose?() }
    }
}

public extension NSColor {
    /// sRGB colour from a 24-bit hex value; AppKit twin of `Color(hex:)`.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
