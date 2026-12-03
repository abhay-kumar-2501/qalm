import AppKit
import SwiftUI

/// A theme resolved for one appearance and one set of accessibility flags: the concrete values
/// views draw with (UI-PRD 3.10). Injected at each surface root with `.qTheme(...)` or
/// `.qThemeRoot(...)`; components read `@Environment(\.qTheme)`.
public struct ResolvedTheme: Sendable, Equatable {
    public let theme: QalmTheme
    public let scheme: QScheme
    public let rendering: QRendering
    /// The palette for `scheme`, with the user's accent applied for `AccentSource.system`.
    public let palette: QalmTheme.Palette
    /// The graphics accent (rev 2.1, N2): the theme's graphics colour (`accent`, or the user's
    /// accent for `system`) moved in lightness until it reaches 3:1 on the worst-case body and plate.
    public let accentGraphic: UInt32

    /// - Parameter systemAccent: the user's macOS accent in `scheme`, used only by themes whose
    ///   accent source is `.system`. Defaults to the blue accent; `ResolvedTheme.live` reads the real one.
    public init(theme: QalmTheme, scheme: QScheme, rendering: QRendering = .standard, systemAccent: UInt32? = nil) {
        self.theme = theme
        self.scheme = scheme
        self.rendering = rendering
        var p = theme.palette(scheme)
        if p.accentSource == .system {
            p.accentFill = systemAccent ?? QSystemAccent.fallback(scheme)
            p.onAccent = QContrast.bestOn(p.accentFill)
            p.accent = p.textPrimary
        }
        palette = p
        let source = p.accentSource == .system ? p.accentFill : p.accent
        let worst = [Self.worstBody(p, scheme), Self.worstPlate(p, scheme)]
        accentGraphic = QContrast.adjusted(source, toReach: 3, against: worst, lighten: scheme == .dark)
    }

    /// Resolves with the live macOS accent.
    @MainActor public static func live(_ theme: QalmTheme, scheme: QScheme, rendering: QRendering = .standard) -> ResolvedTheme {
        ResolvedTheme(theme: theme, scheme: scheme, rendering: rendering,
                      systemAccent: theme.palette(scheme).accentSource == .system ? QSystemAccent.current(scheme) : nil)
    }

    /// The default theme, dark, standard rendering: the environment default.
    public static let standard = ResolvedTheme(theme: ThemeRegistry.defaultTheme, scheme: .dark)

    public var isDark: Bool { scheme == .dark }

    // MARK: Colour

    /// The opaque sRGB hex of a role's colour (for translucent roles, the colour before its opacity).
    public func hex(_ role: QColorRole) -> UInt32 {
        let p = palette
        let ic = rendering.increaseContrast
        switch role {
        case .base, .body, .lensScrim: return p.base
        case .plateSolid: return p.plateSolid
        case .plate: return rendering.opaque ? p.plateSolid : p.plateTint
        case .well: return p.well
        case .line: return p.line
        case .hairline: return ic ? p.line : p.hairline
        case .textPrimary, .hover: return p.textPrimary
        case .textSecondary: return p.textSecondary
        case .textTertiary: return ic ? p.textSecondary : p.textTertiary
        case .accent: return p.accent
        case .accentFill, .selection: return p.accentFill
        case .onAccent: return p.onAccent
        case .accentGraphic, .selectionEdge: return accentGraphic
        case .glow: return p.accent
        case .series2: return p.series2
        case .series3: return p.series3
        case .normal, .normalWash: return p.normal
        case .caution, .cautionWash: return p.caution
        case .warning, .warningWash: return p.warning
        }
    }

    /// The opacity a role is drawn at (1 for opaque roles).
    public func opacity(_ role: QColorRole) -> Double {
        let p = palette
        let opaque = rendering.opaque
        switch role {
        case .body: return opaque ? 1 : p.bodyOpacity
        case .plate: return opaque ? 1 : p.plateOpacity
        case .lensScrim: return opaque ? 1 : p.lensScrimOpacity
        case .hairline: return rendering.increaseContrast ? 1 : p.hairlineOpacity
        case .selection: return p.selectionOpacity
        case .hover: return 0.06
        case .glow: return rendering.showsGlow(scheme) ? 0.5 : 0
        case .normalWash, .cautionWash, .warningWash: return 0.14
        default: return 1
        }
    }

    public func color(_ role: QColorRole) -> Color { Color.q(hex(role), opacity(role)) }

    /// AppKit call sites (UI-PRD 3.10).
    public func nsColor(_ role: QColorRole) -> NSColor { NSColor.q(hex(role), opacity(role)) }

    /// A state colour.
    public func stateColor(_ state: MetricState) -> Color { color(QColor.state(state).role) }

    // MARK: Worst case (UI-PRD 3.2.4)

    /// Surfaces whose worst-case opaque colour the contrast rules use.
    public enum Surface: Sendable, CaseIterable { case body, plate, selection, lensScrim }

    /// The harshest backdrop for a translucent surface: white behind dark, black behind light.
    public var worstBackdrop: UInt32 { scheme == .dark ? 0xFFFFFF : 0x000000 }

    /// A translucent surface composited over the harshest backdrop, ignoring the glass.
    public func worstCase(_ surface: Surface) -> UInt32 {
        let p = palette
        switch surface {
        case .body: return Self.worstBody(p, scheme)
        case .plate: return Self.worstPlate(p, scheme)
        case .selection: return QContrast.composite(p.accentFill, opacity: p.selectionOpacity, over: Self.worstPlate(p, scheme))
        case .lensScrim: return QContrast.composite(p.base, opacity: p.lensScrimOpacity, over: worstBackdrop)
        }
    }

    static func worstBody(_ p: QalmTheme.Palette, _ scheme: QScheme) -> UInt32 {
        QContrast.composite(p.base, opacity: p.bodyOpacity, over: scheme == .dark ? 0xFFFFFF : 0x000000)
    }

    static func worstPlate(_ p: QalmTheme.Palette, _ scheme: QScheme) -> UInt32 {
        QContrast.composite(p.plateTint, opacity: p.plateOpacity, over: worstBody(p, scheme))
    }

    // MARK: Type, shape, motion

    public func typeSpec(_ token: QFont.Token) -> QalmTheme.TypeSpec { theme.type.spec(token) }
    public func font(_ token: QFont.Token) -> Font { QFont.font(typeSpec(token)) }
    public func tracking(_ token: QFont.Token) -> CGFloat { CGFloat(typeSpec(token).tracking) }
    public var shape: QalmTheme.ShapeTable { theme.shape }
    public var motion: QalmTheme.MotionTable { theme.motion }
    /// `labelCase` as a SwiftUI text case (nil: as written).
    public var labelCase: Text.Case? {
        switch theme.labelCase {
        case .uppercase: .uppercase
        case .lowercase: .lowercase
        case nil: nil
        }
    }

    /// A motion token resolved for this rendering (Reduce Motion, Low Power). Nil means "no animation".
    public func animation(_ token: QMotion.Token) -> Animation? {
        QMotion.resolved(token, table: theme.motion, rendering: rendering)
    }

    /// Focus ring width: 3 pt under Increase Contrast.
    public var focusRingWidth: CGFloat { CGFloat(rendering.increaseContrast ? shape.focusRingContrast : shape.focusRing) }

    // MARK: Variants

    public func with(scheme: QScheme) -> ResolvedTheme {
        ResolvedTheme(theme: theme, scheme: scheme, rendering: rendering, systemAccent: systemAccentInput(scheme))
    }

    public func with(rendering: QRendering) -> ResolvedTheme {
        ResolvedTheme(theme: theme, scheme: scheme, rendering: rendering, systemAccent: systemAccentInput(scheme))
    }

    private func systemAccentInput(_ s: QScheme) -> UInt32? {
        palette.accentSource == .system && s == scheme ? palette.accentFill : nil
    }

    /// An AppKit colour for `role` that follows the appearance it is drawn in (for window chrome
    /// that is not SwiftUI). Reads the theme and accent at draw time.
    public static func dynamicNSColor(_ role: QColorRole, theme: @escaping @Sendable () -> QalmTheme,
                                      rendering: QRendering = .standard) -> NSColor {
        NSColor(name: nil) { appearance in
            let scheme: QScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
            let t = theme()
            var accent: UInt32?
            if t.palette(scheme).accentSource == .system {
                appearance.performAsCurrentDrawingAppearance { accent = NSColor.controlAccentColor.qHex }
            }
            return ResolvedTheme(theme: t, scheme: scheme, rendering: rendering, systemAccent: accent).nsColor(role)
        }
    }
}

// MARK: - Environment

private struct QThemeKey: EnvironmentKey {
    static let defaultValue = ResolvedTheme.standard
}

public extension EnvironmentValues {
    /// The resolved Lumen theme. Set at each surface root; the render kit forces any theme and
    /// variant; the Island forces dark.
    var qTheme: ResolvedTheme {
        get { self[QThemeKey.self] }
        set { self[QThemeKey.self] = newValue }
    }
}

public extension View {
    /// Publishes a resolved theme (and its rendering) to the subtree, and the matching SwiftUI
    /// colour scheme so system controls agree.
    func qTheme(_ theme: ResolvedTheme) -> some View {
        environment(\.qTheme, theme)
            .environment(\.qRendering, theme.rendering)
            .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    /// Resolves `theme` from this view's own environment (colour scheme and accessibility
    /// settings, plus Low Power Mode) and publishes it. Use at a surface root; pass `scheme` to
    /// force an appearance (the Island forces `.dark`).
    func qThemeRoot(_ theme: QalmTheme, scheme: QScheme? = nil, lowPower: Bool = false) -> some View {
        modifier(QThemeRootModifier(theme: theme, forcedScheme: scheme, lowPower: lowPower))
    }
}

private struct QThemeRootModifier: ViewModifier {
    let theme: QalmTheme
    let forcedScheme: QScheme?
    let lowPower: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func body(content: Content) -> some View {
        let scheme = forcedScheme ?? (colorScheme == .dark ? .dark : .light)
        let rendering = QRendering(reduceMotion: reduceMotion, increaseContrast: contrast == .increased,
                                   reduceTransparency: reduceTransparency,
                                   differentiateWithoutColor: differentiate, lowPower: lowPower)
        let resolved = ResolvedTheme.live(theme, scheme: scheme, rendering: rendering)
        content.qTheme(resolved)
    }
}
