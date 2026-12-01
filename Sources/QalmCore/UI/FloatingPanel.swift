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
/// Panel background style (spec 3.5). `system` is the v1 material look.
public enum PanelChrome: Sendable, Equatable { case hud, system }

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

    /// The chrome `setContent(_:)` uses: the `appearance.style` setting, kept current by
    /// `HUDEnvironment` (the shell's instance). Default `.hud`, the setting's default.
    public static var defaultChrome: PanelChrome = .hud

    /// Hosts a SwiftUI view with the current `appearance.style` chrome (v1 entry point).
    public func setContent<Content: View>(_ view: Content?) {
        setContent(view, chrome: Self.defaultChrome)
    }

    /// Hosts a SwiftUI view on the given chrome (spec 3.5):
    /// - `.system`: the v1 look, a rounded `.popover` material.
    /// - `.hud`: follows the system appearance; the `.popover` material under `panel` at
    ///   `panelBackgroundOpacity` (`panelBackgroundOpacityDark` in dark) with a 1 pt `hairline`
    ///   edge and `radiusPanel` continuous corners; opaque `panel` with an `hcLine` edge under
    ///   Reduce Transparency or Increase Contrast (spec 5.5). The shadow is the window's own,
    ///   re-shaped to the rounded corners (`invalidateShadow`): a layer shadow drawn with the
    ///   shadow tokens would be clipped by the borderless window's frame.
    public func setContent<Content: View>(_ view: Content?, chrome: PanelChrome) {
        guard let view else {
            contentView = nil
            return
        }
        let host = NSHostingView(rootView: view)
        host.translatesAutoresizingMaskIntoConstraints = false
        let container: NSView
        switch chrome {
        case .system:
            appearance = nil
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 12
            effect.layer?.masksToBounds = true
            container = effect
        case .hud:
            appearance = nil
            container = HUDPanelBackgroundView(accessibility: HUDAccessibility.current())
        }
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container
        currentChrome = chrome
        invalidateShadow()
    }

    /// The chrome of the content set last.
    public private(set) var currentChrome: PanelChrome?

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

/// The AppKit background of a HUD panel (spec 5.5): the `.popover` material with the `panel`
/// tint over it and a `hairline` edge, or opaque `panel` with an `hcLine` edge under Reduce
/// Transparency or Increase Contrast. Follows the window's appearance: the dynamic colours are
/// resolved again whenever the effective appearance changes (a CGColor is a fixed value).
@MainActor final class HUDPanelBackgroundView: NSView {
    let accessibility: HUDAccessibility
    private let tint = NSView()

    var isOpaqueBackground: Bool { accessibility.reduceTransparency || accessibility.increaseContrast }

    init(accessibility: HUDAccessibility) {
        self.accessibility = accessibility
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = HUDMetrics.radiusPanel
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = HUDMetrics.hairline
        if !isOpaqueBackground {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.autoresizingMask = [.width, .height]
            addSubview(effect)
            tint.wantsLayer = true
            tint.autoresizingMask = [.width, .height]
            addSubview(tint)
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { applyColors() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// The edge: `hairline`, or `hcLine` under Increase Contrast.
    var edgeColor: NSColor { HUDColor.nsColor(accessibility.increaseContrast ? \.hcLine : \.hairline) }

    /// The tint over the material: `panel` at `panelBackgroundOpacity` (light) or
    /// `panelBackgroundOpacityDark` (dark).
    static var tintColor: NSColor {
        let theme = HUDTheme.current
        return HUDColor.nsColor(light: theme.palette.panel, dark: theme.darkPalette.panel,
                                lightAlpha: HUDMetrics.panelBackgroundOpacity,
                                darkAlpha: HUDMetrics.panelBackgroundOpacityDark)
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = edgeColor.cgColor
            if isOpaqueBackground {
                layer?.backgroundColor = HUDColor.nsColor(\.panel).cgColor
            } else {
                tint.layer?.backgroundColor = Self.tintColor.cgColor
            }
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
