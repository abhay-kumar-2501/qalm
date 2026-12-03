import AppKit
import SwiftUI

/// What Lumen may draw right now: the macOS accessibility flags plus Low Power Mode, as a
/// plain value read from the environment (`\.qRendering`). Components never query AppKit.
/// `opaque` is the single switch for Reduce Transparency and Increase Contrast (UI-PRD 3.5).
public struct QRendering: Sendable, Equatable {
    public var reduceMotion: Bool
    public var increaseContrast: Bool
    public var reduceTransparency: Bool
    public var differentiateWithoutColor: Bool
    public var lowPower: Bool

    public init(reduceMotion: Bool = false, increaseContrast: Bool = false, reduceTransparency: Bool = false,
                differentiateWithoutColor: Bool = false, lowPower: Bool = false) {
        self.reduceMotion = reduceMotion
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
        self.differentiateWithoutColor = differentiateWithoutColor
        self.lowPower = lowPower
    }

    public static let standard = QRendering()

    /// From the legacy flags (bridge for `HUDEnvironment` users).
    public init(_ accessibility: HUDAccessibility, lowPower: Bool = false) {
        self.init(reduceMotion: accessibility.reduceMotion, increaseContrast: accessibility.increaseContrast,
                  reduceTransparency: accessibility.reduceTransparency,
                  differentiateWithoutColor: accessibility.differentiateWithoutColor, lowPower: lowPower)
    }

    /// Reads `NSWorkspace` and `ProcessInfo` now.
    @MainActor public static func current() -> QRendering {
        QRendering(HUDAccessibility.current(), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Opaque `base` frame and bands, `plateSolid` plates, glass controls become `plateSolid`.
    public var opaque: Bool { reduceTransparency || increaseContrast }
    /// Every plate and the frame get a 1 pt `line` edge.
    public var drawsLineEdges: Bool { increaseContrast }
    /// `textTertiary` is drawn as `textSecondary`.
    public var promotesTertiary: Bool { increaseContrast }
    /// Chart fills (the accent gradient under a line) are drawn.
    public var showsChartFills: Bool { !increaseContrast }
    /// The static `glow` of live things: dark appearance only, never when opaque.
    public func showsGlow(_ scheme: QScheme) -> Bool { scheme == .dark && !opaque }
    /// Shape glyphs are forced where colour would otherwise carry state alone.
    public var forcesStateGlyphs: Bool { differentiateWithoutColor }
}

private struct QRenderingKey: EnvironmentKey {
    static let defaultValue = QRendering.standard
}

private struct QSurfaceVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

private struct QGlassRendererKey: EnvironmentKey {
    static let defaultValue: (any QGlassRenderer)? = nil
}

public extension EnvironmentValues {
    /// Accessibility and power state. Set by `.qTheme(_:)`.
    var qRendering: QRendering {
        get { self[QRenderingKey.self] }
        set { self[QRenderingKey.self] = newValue }
    }

    /// True only while the surface's window is on screen, not occluded, and the display is awake
    /// (UI-PRD 3.7.2). The panel host sets it; kit components skip animation and periodic work
    /// when it is false. Defaults to true so a view laid out on its own still draws.
    var qSurfaceVisible: Bool {
        get { self[QSurfaceVisibleKey.self] }
        set { self[QSurfaceVisibleKey.self] = newValue }
    }

    /// When set, `QGlass` draws through this renderer instead of real glass (the render kit's
    /// simulated glass; never set in the app).
    var qGlassRenderer: (any QGlassRenderer)? {
        get { self[QGlassRendererKey.self] }
        set { self[QGlassRendererKey.self] = newValue }
    }
}

public extension View {
    func qSurfaceVisible(_ visible: Bool) -> some View { environment(\.qSurfaceVisible, visible) }
}

// MARK: - Glass renderer seam (UI-PRD 3.10, 10.3)

/// The shape of a piece of glass.
public enum QGlassShape: Sendable, Equatable {
    case roundedRect(cornerRadius: CGFloat)
    case capsule
    case circle
}

/// What `QGlass` asks a renderer to draw behind its content.
public struct QGlassRequest: Sendable, Equatable {
    public var shape: QGlassShape
    /// 0 for the panel frame, 1 for a control on a band.
    public var depth: Int
    public var interactive: Bool
    /// Optional tint (sRGB hex) for tinted glass, such as a prominent glass button.
    public var tint: UInt32?
    public var scheme: QScheme

    public init(shape: QGlassShape, depth: Int, interactive: Bool = false, tint: UInt32? = nil, scheme: QScheme) {
        self.shape = shape
        self.depth = depth
        self.interactive = interactive
        self.tint = tint
        self.scheme = scheme
    }
}

/// Draws a stand-in for Liquid Glass (the render kit's simulated glass). Lives behind
/// `\.qGlassRenderer`; no simulation code ships in the app.
public protocol QGlassRenderer: Sendable {
    @MainActor func background(for request: QGlassRequest) -> AnyView
}
