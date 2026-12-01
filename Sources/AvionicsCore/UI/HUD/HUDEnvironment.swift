import AppKit
import Observation
import SwiftUI

/// The four macOS display accessibility flags the HUD reacts to (spec 5.7).
public struct HUDAccessibility: Sendable, Equatable {
    public var reduceMotion: Bool
    public var increaseContrast: Bool
    public var reduceTransparency: Bool
    public var differentiateWithoutColor: Bool

    public init(reduceMotion: Bool = false, increaseContrast: Bool = false,
                reduceTransparency: Bool = false, differentiateWithoutColor: Bool = false) {
        self.reduceMotion = reduceMotion
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
        self.differentiateWithoutColor = differentiateWithoutColor
    }

    public static let standard = HUDAccessibility()

    /// Reads the flags from `NSWorkspace.shared`.
    @MainActor public static func current() -> HUDAccessibility {
        let ws = NSWorkspace.shared
        return HUDAccessibility(reduceMotion: ws.accessibilityDisplayShouldReduceMotion,
                                increaseContrast: ws.accessibilityDisplayShouldIncreaseContrast,
                                reduceTransparency: ws.accessibilityDisplayShouldReduceTransparency,
                                differentiateWithoutColor: ws.accessibilityDisplayShouldDifferentiateWithoutColor)
    }
}

/// `appearance.style` (spec 5.8): the HUD look, or the v1 material look as an escape hatch.
public enum AppearanceStyle: String, Codable, Sendable, CaseIterable {
    case hud, system
}

public extension SettingKey where Value == AppearanceStyle {
    /// `appearance.style`, default `hud`.
    static var appearanceStyle: SettingKey<AppearanceStyle> { SettingKey<AppearanceStyle>("appearance.style", default: .hud) }
}

public extension SettingKey where Value == Bool {
    /// `appearance.glow`, `appearance.grid`, `appearance.scanlines` (Settings > Appearance), default on.
    /// Increase Contrast and Reduce Transparency switch the layers off whatever these say.
    static var appearanceGlow: SettingKey<Bool> { SettingKey<Bool>("appearance.glow", default: true) }
    static var appearanceGrid: SettingKey<Bool> { SettingKey<Bool>("appearance.grid", default: true) }
    static var appearanceScanlines: SettingKey<Bool> { SettingKey<Bool>("appearance.scanlines", default: true) }
}

/// What the HUD may draw right now: the appearance settings combined with the accessibility flags.
/// A plain value, so components get it from the SwiftUI environment and never query AppKit.
public struct HUDRendering: Sendable, Equatable {
    public var style: AppearanceStyle
    public var accessibility: HUDAccessibility
    public var glowSetting: Bool
    public var gridSetting: Bool
    public var scanlinesSetting: Bool

    public init(style: AppearanceStyle = .hud, accessibility: HUDAccessibility = .standard,
                glowSetting: Bool = true, gridSetting: Bool = true, scanlinesSetting: Bool = true) {
        self.style = style
        self.accessibility = accessibility
        self.glowSetting = glowSetting
        self.gridSetting = gridSetting
        self.scanlinesSetting = scanlinesSetting
    }

    public static let standard = HUDRendering()

    /// Glow: not under Increase Contrast (5.5). Never on text.
    public var showsGlow: Bool { glowSetting && !accessibility.increaseContrast }
    /// Background grid: not under Increase Contrast.
    public var showsGrid: Bool { gridSetting && !accessibility.increaseContrast }
    /// Scanlines: not under Increase Contrast or Reduce Transparency. Never animated.
    public var showsScanlines: Bool {
        scanlinesSetting && !accessibility.increaseContrast && !accessibility.reduceTransparency
    }
    /// Opaque `panel` instead of blur: under Reduce Transparency or Increase Contrast.
    public var opaqueBackground: Bool { accessibility.reduceTransparency || accessibility.increaseContrast }
    /// State glyphs (▲ ✕) are always shown; this adds them in places that would otherwise use
    /// colour alone, such as annunciator lamps (5.7, Differentiate Without Colour).
    public var forcesStateGlyphs: Bool { accessibility.differentiateWithoutColor }
}

/// Reads the accessibility flags (and their change notification) and the appearance settings,
/// and publishes the combination as `rendering`. Lives in `AppContext.hud`.
///
/// SwiftUI: put `.hudRendering(context.hud.rendering)` (or `.hudEnvironment(context.hud)`) on a
/// panel's root; components read `@Environment(\.hudRendering)`. AppKit code observes with `observe`.
@MainActor @Observable public final class HUDEnvironment {
    public private(set) var rendering: HUDRendering

    public var accessibility: HUDAccessibility { rendering.accessibility }
    public var style: AppearanceStyle { rendering.style }

    @ObservationIgnored private let readFlags: @MainActor () -> HUDAccessibility
    @ObservationIgnored private let settings: (any SettingsStoring)?
    @ObservationIgnored private var tokens: [ObservationToken] = []
    @ObservationIgnored private var workspaceObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let observers = ObserverList<(HUDRendering) -> Void>()

    /// - Parameters:
    ///   - settings: source of `appearance.*`; nil uses the defaults.
    ///   - readFlags: injectable for tests; the default reads `NSWorkspace.shared`.
    ///   - observeSystem: listen for `accessibilityDisplayOptionsDidChangeNotification` (off in tests).
    public init(settings: (any SettingsStoring)? = nil,
                readFlags: @escaping @MainActor () -> HUDAccessibility = { HUDAccessibility.current() },
                observeSystem: Bool = true) {
        self.settings = settings
        self.readFlags = readFlags
        rendering = HUDRendering(accessibility: readFlags())
        rendering = compute()
        if settings != nil { FloatingPanel.defaultChrome = rendering.style == .hud ? .hud : .system }
        if let settings {
            tokens.append(settings.observe(.appearanceStyle) { [weak self] _ in self?.refresh() })
            tokens.append(settings.observe(.appearanceGlow) { [weak self] _ in self?.refresh() })
            tokens.append(settings.observe(.appearanceGrid) { [weak self] _ in self?.refresh() })
            tokens.append(settings.observe(.appearanceScanlines) { [weak self] _ in self?.refresh() })
        }
        if observeSystem {
            workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    /// Re-reads flags and settings; notifies observers when something changed.
    public func refresh() {
        let next = compute()
        guard next != rendering else { return }
        rendering = next
        if settings != nil { FloatingPanel.defaultChrome = next.style == .hud ? .hud : .system }
        observers.all.forEach { $0(next) }
    }

    public func observe(_ onChange: @escaping @MainActor (HUDRendering) -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func compute() -> HUDRendering {
        HUDRendering(style: settings?.get(.appearanceStyle) ?? .hud,
                     accessibility: readFlags(),
                     glowSetting: settings?.get(.appearanceGlow) ?? true,
                     gridSetting: settings?.get(.appearanceGrid) ?? true,
                     scanlinesSetting: settings?.get(.appearanceScanlines) ?? true)
    }
}

private struct HUDRenderingKey: EnvironmentKey {
    static let defaultValue = HUDRendering.standard
}

public extension EnvironmentValues {
    /// The HUD's appearance and accessibility state. Components read this, never AppKit.
    var hudRendering: HUDRendering {
        get { self[HUDRenderingKey.self] }
        set { self[HUDRenderingKey.self] = newValue }
    }
}

public extension View {
    /// Publishes a rendering state to the subtree.
    func hudRendering(_ rendering: HUDRendering) -> some View {
        environment(\.hudRendering, rendering)
    }

    /// Publishes the live environment to the subtree; re-renders when flags or settings change.
    func hudEnvironment(_ hud: HUDEnvironment) -> some View {
        modifier(HUDEnvironmentModifier(hud: hud))
    }
}

private struct HUDEnvironmentModifier: ViewModifier {
    let hud: HUDEnvironment
    func body(content: Content) -> some View {
        content.environment(\.hudRendering, hud.rendering)
    }
}
