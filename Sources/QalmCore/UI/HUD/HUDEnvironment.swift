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

public extension SettingKey where Value == Bool {
    /// `appearance.haptics` (default on). The other `appearance.*` switches (style, ripple,
    /// breathing, sound, glow, grid, scanlines) are retired; `AppearanceSettingsMigration` drops them.
    static var appearanceHaptics: SettingKey<Bool> { SettingKey<Bool>("appearance.haptics", default: true) }
}

/// The HUD look is the Island's alone; every other surface uses the native macOS look.
/// What the HUD may draw right now: the appearance settings combined with the accessibility flags.
/// A plain value, so components get it from the SwiftUI environment and never query AppKit.
public struct HUDRendering: Sendable, Equatable {
    public var accessibility: HUDAccessibility
    public var glowSetting: Bool
    public var gridSetting: Bool
    public var scanlinesSetting: Bool
    public var rippleSetting: Bool
    public var breathingSetting: Bool

    public init(accessibility: HUDAccessibility = .standard,
                glowSetting: Bool = true, gridSetting: Bool = true, scanlinesSetting: Bool = true,
                rippleSetting: Bool = true, breathingSetting: Bool = true) {
        self.rippleSetting = rippleSetting
        self.breathingSetting = breathingSetting
        self.accessibility = accessibility
        self.glowSetting = glowSetting
        self.gridSetting = gridSetting
        self.scanlinesSetting = scanlinesSetting
    }

    public static let standard = HUDRendering()

    /// Glow, grid and scanlines are not part of the qalm look: always false (the settings are ignored).
    public var showsGlow: Bool { false }
    public var showsGrid: Bool { false }
    public var showsScanlines: Bool { false }
    /// Ripple and breathing are no longer user settings: both fields stay true unless a test sets
    /// them, and Reduce Motion still turns them off.
    /// A ripple travels outward from the point of action; under Reduce Motion it fades in place.
    public var showsRipple: Bool { rippleSetting && !accessibility.reduceMotion }
    /// Finite breath groups run; never under Reduce Motion.
    public var breathes: Bool { breathingSetting && !accessibility.reduceMotion }
    /// Opaque `panel` instead of blur: under Reduce Transparency or Increase Contrast.
    public var opaqueBackground: Bool { accessibility.reduceTransparency || accessibility.increaseContrast }
    /// State glyphs (▲ ✕) are always shown; this adds them in places that would otherwise use
    /// colour alone, such as status lights (5.7, Differentiate Without Colour).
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

    @ObservationIgnored private let readFlags: @MainActor () -> HUDAccessibility
    @ObservationIgnored private let settings: (any SettingsStoring)?
    @ObservationIgnored private var workspaceObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let observers = ObserverList<(HUDRendering) -> Void>()

    /// - Parameters:
    ///   - settings: kept for API stability; the remaining appearance setting (haptics) does not
    ///     affect rendering.
    ///   - readFlags: injectable for tests; the default reads `NSWorkspace.shared`.
    ///   - observeSystem: listen for `accessibilityDisplayOptionsDidChangeNotification` (off in tests).
    public init(settings: (any SettingsStoring)? = nil,
                readFlags: @escaping @MainActor () -> HUDAccessibility = { HUDAccessibility.current() },
                observeSystem: Bool = true) {
        self.settings = settings
        self.readFlags = readFlags
        rendering = HUDRendering(accessibility: readFlags())
        rendering = compute()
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
        observers.all.forEach { $0(next) }
    }

    public func observe(_ onChange: @escaping @MainActor (HUDRendering) -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func compute() -> HUDRendering {
        HUDRendering(accessibility: readFlags())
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
