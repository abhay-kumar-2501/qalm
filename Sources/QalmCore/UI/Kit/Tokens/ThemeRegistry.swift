import Foundation
import Synchronization

/// The built-in themes, the default, theme decoding with validation, and the appearance settings
/// keys (UI-PRD 3.2.2, 3.2.5, 3.10).
public enum ThemeRegistry {
    /// The default theme. The owner picks it at the P6 review; changing it is this one line.
    public static let defaultID = "ion"

    public static let builtIn: [QalmTheme] = [ion, sage, system]
    public static var builtInIDs: [String] { builtIn.map(\.id) }
    public static var defaultTheme: QalmTheme { theme(id: defaultID) }

    /// The built-in theme with `id`, or the default when there is none.
    public static func theme(id: String) -> QalmTheme {
        builtIn.first { $0.id == id } ?? builtIn.first { $0.id == defaultID } ?? ion
    }

    // MARK: Decoding

    /// Decodes a theme file. Unknown keys are ignored; missing additive tokens take defaults.
    /// Throws when the JSON is malformed, the schema is unsupported, or the palette fails the
    /// contrast rules of UI-PRD 3.2.4.
    public static func decode(_ data: Data) throws -> QalmTheme {
        let raw = try JSONDecoder().decode(QalmTheme.self, from: data)
        let theme = try QalmTheme.migrate(from: raw)
        let problems = ThemeValidation.violations(theme)
        guard problems.isEmpty else { throw ThemeError.contrast(problems) }
        return theme
    }

    /// `decode`, falling back to the default theme on any failure.
    public static func load(_ data: Data) -> QalmTheme {
        (try? decode(data)) ?? defaultTheme
    }

    // MARK: Legacy bridge

    private static let activeID = Mutex(defaultID)

    /// The theme the deprecated `HUD*` / `Native*` forwards read (UI-PRD 3.10, legacy bridge).
    /// Set by the shell when `appearance.theme` changes; dynamic bridge colours pick it up on the
    /// next draw. New code reads `\.qTheme` instead.
    public static var active: QalmTheme {
        get { theme(id: activeThemeID) }
        set { activeID.withLock { $0 = theme(id: newValue.id).id } }
    }

    /// The id of `active` (a built-in id).
    public static var activeThemeID: String { activeID.withLock { $0 } }

    // MARK: Built-in themes (UI-PRD 3.2.2)

    /// Cool graphite with electric violet (proposed default).
    public static let ion = QalmTheme(
        id: "ion", name: "Ion",
        dark: .init(base: 0x0B0D14, plateSolid: 0x171A22, well: 0x06070B, line: 0x8A90A3,
                    textPrimary: 0xF4F5FA, textSecondary: 0xC6CAD8, textTertiary: 0xA7ACBD,
                    accent: 0xABA3FF, accentFill: 0x6A55F5, onAccent: 0xFFFFFF,
                    series2: 0x5CC8E8, series3: 0xC2B8A3,
                    normal: 0x62D68C, caution: 0xF2B84B, warning: 0xFF8F85, dark: true),
        light: .init(base: 0xF3F4F8, plateSolid: 0xFFFFFF, well: 0xE6E8EE, line: 0x6A7080,
                     textPrimary: 0x0E1018, textSecondary: 0x363B4A, textTertiary: 0x4E5464,
                     accent: 0x4A3AD0, accentFill: 0x5B47E8, onAccent: 0xFFFFFF,
                     series2: 0x0E6C8A, series3: 0x6B6557,
                     normal: 0x165E36, caution: 0x744E00, warning: 0xA8231C, dark: false))

    /// Green-tinted graphite with the brand's pond teal; matches the logo and app icon.
    public static let sage = QalmTheme(
        id: "sage", name: "Sage",
        dark: .init(base: 0x0B1210, plateSolid: 0x161F1C, well: 0x060A09, line: 0x86958F,
                    textPrimary: 0xF2F7F5, textSecondary: 0xC3CFCB, textTertiary: 0xA3B2AD,
                    accent: 0x8CC7BA, accentFill: 0x2C6E63, onAccent: 0xFFFFFF,
                    series2: 0x5CC8E8, series3: 0xC2B8A3,
                    normal: 0x62D68C, caution: 0xF2B84B, warning: 0xFF8F85, dark: true),
        light: .init(base: 0xF2F6F4, plateSolid: 0xFFFFFF, well: 0xE5EBE8, line: 0x66736F,
                     textPrimary: 0x0D1513, textSecondary: 0x34403D, textTertiary: 0x4B5753,
                     accent: 0x22594F, accentFill: 0x2C6E63, onAccent: 0xFFFFFF,
                     series2: 0x0E6C8A, series3: 0x6B6557,
                     normal: 0x165E36, caution: 0x744E00, warning: 0xA8231C, dark: false))

    /// Neutral greys and the user's macOS accent. `accentFill` / `onAccent` here are the default
    /// blue and are replaced at resolve time (`AccentSource.system`); `accent` is `textPrimary`.
    public static let system = QalmTheme(
        id: "system", name: "System",
        dark: systemDark,
        light: .init(base: 0xF4F4F6, plateSolid: 0xFFFFFF, well: 0xE8E8EC, line: 0x6C6C74,
                     textPrimary: 0x111113, textSecondary: 0x3A3A40, textTertiary: 0x515157,
                     accent: 0x111113, accentFill: 0x007AFF, onAccent: 0x000000,
                     series2: 0x0E6C8A, series3: 0x6B6557,
                     normal: 0x165E36, caution: 0x744E00, warning: 0xA8231C, accentSource: .system, dark: false))

    /// `system` dark. Its selection tint is 26%, not 30%: with a bright user accent (yellow,
    /// orange, green) 30% drops `textSecondary` on `selection` to 4.08:1; 26% keeps every macOS
    /// accent at 4.5:1 or better (P1 fix to UI-PRD 3.2.1, noted in the P1 report).
    private static var systemDark: QalmTheme.Palette {
        var p = QalmTheme.Palette(base: 0x0E0E10, plateSolid: 0x1A1A1D, well: 0x070708, line: 0x8C8C94,
                    textPrimary: 0xF5F5F7, textSecondary: 0xC8C8CE, textTertiary: 0xA9A9B1,
                    accent: 0xF5F5F7, accentFill: 0x0A84FF, onAccent: 0x000000,
                    series2: 0x5CC8E8, series3: 0xC2B8A3,
                    normal: 0x62D68C, caution: 0xF2B84B, warning: 0xFF8F85, accentSource: .system, dark: true)
        p.selectionOpacity = 0.26
        return p
    }
}

/// `appearance.mode`: which appearance qalm's windows use. Applied by setting each qalm
/// window's `appearance`; no system setting is written.
public enum AppearanceMode: String, Codable, Sendable, CaseIterable {
    case system, dark, light

    /// The `NSAppearance.Name` to set on a window, or nil to follow the system.
    public var scheme: QScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

public extension SettingKey where Value == String {
    /// `appearance.theme` = `ion` | `sage` | `system` (additive; Settings > General > Appearance).
    /// Unknown values resolve to the default theme.
    static var appearanceTheme: SettingKey<String> { SettingKey<String>("appearance.theme", default: ThemeRegistry.defaultID) }
    /// `appearance.mode` = `system` (default) | `dark` | `light`. Read with `AppearanceMode(rawValue:)`;
    /// unknown values mean `system`.
    static var appearanceMode: SettingKey<String> { SettingKey<String>("appearance.mode", default: AppearanceMode.system.rawValue) }
}

/// The contrast rules of UI-PRD 3.2.4, checked on every theme that decodes. The independent
/// recomputation lives in `ThemeContrastTests`.
public enum ThemeValidation {
    /// Human-readable failures; empty when the theme passes. Structural problems (opacities
    /// outside 0...1, springs that never settle, negative durations) are reported first and stop
    /// the contrast checks, so a malformed theme always falls back to the default.
    public static func violations(_ theme: QalmTheme) -> [String] {
        let structural = structuralViolations(theme)
        guard structural.isEmpty else { return structural }
        var out: [String] = []
        for scheme in QScheme.allCases {
            let accents = theme.palette(scheme).accentSource == .system
                ? QSystemAccent.samples(scheme) : [theme.palette(scheme).accentFill]
            for accent in accents {
                let r = ResolvedTheme(theme: theme, scheme: scheme, systemAccent: accent)
                let p = r.palette
                let tag = "\(theme.id) \(scheme.rawValue) accent \(QHex.string(accent))"
                let surfaces: [(String, UInt32)] = [
                    ("body", r.worstCase(.body)), ("plate", r.worstCase(.plate)),
                    ("plateSolid", p.plateSolid), ("well", p.well),
                ]
                let selection = r.worstCase(.selection)
                func check(_ name: String, _ fg: UInt32, _ bg: (String, UInt32), _ min: Double) {
                    let v = QContrast.ratio(fg, bg.1)
                    if v < min { out.append("\(tag): \(name) on \(bg.0) \(String(format: "%.2f", v)) < \(min)") }
                }
                for s in surfaces {
                    for (n, c) in [("textPrimary", p.textPrimary), ("textSecondary", p.textSecondary),
                                   ("textTertiary", p.textTertiary), ("accent", p.accent)] {
                        check(n, c, s, 4.5)
                    }
                    for (n, c) in [("line", p.line), ("normal", p.normal), ("caution", p.caution),
                                   ("warning", p.warning), ("series2", p.series2), ("series3", p.series3)] {
                        check(n, c, s, 3)
                    }
                }
                for s in surfaces[0...1] { check("accentGraphic", r.hex(.accentGraphic), s, 3) }
                for (n, c) in [("textPrimary", p.textPrimary), ("textSecondary", p.textSecondary), ("accent", p.accent)] {
                    check(n, c, ("selection", selection), 4.5)
                }
                // `line` on a selection is guaranteed for the theme's own accent (the default blue
                // for `system`); a bright user accent cannot keep a mid-grey line at 3:1.
                if accent == accents[0] { check("line", p.line, ("selection", selection), 3) }
                check("onAccent", p.onAccent, ("accentFill", p.accentFill), 4.5)
            }
        }
        return out
    }

    /// Values that would make drawing or motion misbehave, whatever the colours.
    public static func structuralViolations(_ theme: QalmTheme) -> [String] {
        var out: [String] = []
        func unit(_ name: String, _ v: Double) {
            if !v.isFinite || v < 0 || v > 1 { out.append("\(theme.id): \(name) \(v) is outside 0...1") }
        }
        func nonNegative(_ name: String, _ v: Double) {
            if !v.isFinite || v < 0 { out.append("\(theme.id): \(name) \(v) is negative or not finite") }
        }
        func positive(_ name: String, _ v: Double) {
            if !v.isFinite || v <= 0 { out.append("\(theme.id): \(name) \(v) must be greater than 0") }
        }
        for scheme in QScheme.allCases {
            let p = theme.palette(scheme)
            let s = scheme.rawValue
            unit("\(s).hairlineOpacity", p.hairlineOpacity)
            unit("\(s).bodyOpacity", p.bodyOpacity)
            unit("\(s).plateOpacity", p.plateOpacity)
            unit("\(s).selectionOpacity", p.selectionOpacity)
            unit("\(s).lensScrimOpacity", p.lensScrimOpacity)
        }
        let m = theme.motion
        // A spring with damping <= 0 never settles (endless work); response must be positive.
        for (name, spring) in [("glide", m.glide), ("select", m.select), ("settle", m.settle), ("press", m.press),
                               ("morphOpen", m.morphOpen), ("morphClose", m.morphClose)] {
            positive("motion.\(name).response", spring.response)
            positive("motion.\(name).damping", spring.damping)
        }
        for (name, v) in [("value", m.value), ("level", m.level), ("surfaceIn", m.surfaceIn), ("surfaceOut", m.surfaceOut),
                          ("resize", m.resize), ("spark", m.spark), ("sparkRise", m.sparkRise), ("sweep", m.sweep),
                          ("staggerStep", m.staggerStep), ("staggerCap", m.staggerCap), ("fade", m.fade)] {
            nonNegative("motion.\(name)", v)
        }
        positive("motion.pressScale", m.pressScale)
        positive("motion.surfaceInScale", m.surfaceInScale)
        for token in QFont.Token.allCases {
            let spec = theme.type.spec(token)
            positive("type.\(token.rawValue).size", spec.size)
            positive("type.\(token.rawValue).lineHeight", spec.lineHeight)
        }
        return out
    }
}
