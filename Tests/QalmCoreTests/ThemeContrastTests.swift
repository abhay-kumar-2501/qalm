import Foundation
import Testing
@testable import QalmCore

/// UI-PRD 3.2.4 and 7.1: the contrast matrix recomputed from token values, for every built-in
/// theme, both appearances, on the worst-case backdrops (pure white behind dark surfaces, pure
/// black behind light ones; the glass is ignored). The WCAG math is written out here on purpose,
/// independent of `QContrast`, so a bug in the production math cannot hide a failing palette.
@Suite struct ThemeContrastTests {
    // MARK: Independent WCAG 2.x math

    static func lum(_ hex: UInt32) -> Double {
        func ch(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * ch((hex >> 16) & 0xFF) + 0.7152 * ch((hex >> 8) & 0xFF) + 0.0722 * ch(hex & 0xFF)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func over(_ top: UInt32, _ alpha: Double, _ bottom: UInt32) -> UInt32 {
        var out: UInt32 = 0
        for shift: UInt32 in [16, 8, 0] {
            let t = Double((top >> shift) & 0xFF), b = Double((bottom >> shift) & 0xFF)
            out |= UInt32((t * alpha + b * (1 - alpha)).rounded()) << shift
        }
        return out
    }

    /// One case: a theme, an appearance and the accent in force (the user's accent for `system`).
    struct Case: CustomStringConvertible {
        let theme: QalmTheme
        let scheme: QScheme
        let accentFill: UInt32
        var description: String { "\(theme.id) \(scheme.rawValue) accent \(QHex.string(accentFill))" }

        var raw: QalmTheme.Palette { theme.palette(scheme) }
        var isSystem: Bool { raw.accentSource == .system }
        /// Text accent: `textPrimary` for the `system` theme (UI-PRD 3.2.2).
        var accent: UInt32 { isSystem ? raw.textPrimary : raw.accent }
        var onAccent: UInt32 {
            guard isSystem else { return raw.onAccent }
            return ThemeContrastTests.ratio(0, accentFill) >= ThemeContrastTests.ratio(0xFFFFFF, accentFill) ? 0 : 0xFFFFFF
        }
        var backdrop: UInt32 { scheme == .dark ? 0xFFFFFF : 0x000000 }
        var body: UInt32 { ThemeContrastTests.over(raw.base, raw.bodyOpacity, backdrop) }
        var plate: UInt32 {
            // Dark: a further base at 50% over body. Light: white at 55% over body.
            scheme == .dark ? ThemeContrastTests.over(raw.base, 0.5, body) : ThemeContrastTests.over(0xFFFFFF, 0.55, body)
        }
        var selection: UInt32 { ThemeContrastTests.over(accentFill, raw.selectionOpacity, plate) }
        var resolved: ResolvedTheme { ResolvedTheme(theme: theme, scheme: scheme, systemAccent: isSystem ? accentFill : nil) }
    }

    static var cases: [Case] {
        ThemeRegistry.builtIn.flatMap { theme in
            QScheme.allCases.flatMap { scheme -> [Case] in
                let p = theme.palette(scheme)
                let accents = p.accentSource == .system ? QSystemAccent.samples(scheme) : [p.accentFill]
                return accents.map { Case(theme: theme, scheme: scheme, accentFill: $0) }
            }
        }
    }

    // MARK: The matrix

    @Test func textReachesAAOnEveryTokenSurface() {
        for c in Self.cases {
            let p = c.raw
            let surfaces: [(String, UInt32)] = [("body", c.body), ("plate", c.plate),
                                                ("plateSolid", p.plateSolid), ("well", p.well)]
            let texts: [(String, UInt32)] = [("textPrimary", p.textPrimary), ("textSecondary", p.textSecondary),
                                             ("textTertiary", p.textTertiary), ("accent", c.accent)]
            for (sn, s) in surfaces {
                for (tn, t) in texts {
                    let r = Self.ratio(t, s)
                    #expect(r >= 4.5, "\(c): \(tn) on \(sn) = \(r)")
                }
            }
        }
    }

    /// On `selection` only primary, secondary (tertiary is promoted) and the accent are allowed.
    @Test func textOnSelectionReachesAA() {
        for c in Self.cases {
            for (tn, t) in [("textPrimary", c.raw.textPrimary), ("textSecondary", c.raw.textSecondary), ("accent", c.accent)] {
                let r = Self.ratio(t, c.selection)
                #expect(r >= 4.5, "\(c): \(tn) on selection = \(r)")
            }
        }
    }

    @Test func linesStatesAndSeriesReachThreeToOne() {
        for c in Self.cases {
            let p = c.raw
            let graphics: [(String, UInt32)] = [("line", p.line), ("normal", p.normal), ("caution", p.caution),
                                                ("warning", p.warning), ("series2", p.series2), ("series3", p.series3)]
            for (sn, s) in [("body", c.body), ("plate", c.plate), ("plateSolid", p.plateSolid), ("well", p.well)] {
                for (gn, g) in graphics {
                    let r = Self.ratio(g, s)
                    #expect(r >= 3, "\(c): \(gn) on \(sn) = \(r)")
                }
            }
            // `line` on a selection, for the theme's own accent (default blue for `system`).
            if c.accentFill == (c.isSystem ? QSystemAccent.samples(c.scheme)[0] : p.accentFill) {
                #expect(Self.ratio(p.line, c.selection) >= 3, "\(c): line on selection")
            }
        }
    }

    @Test func onAccentReachesAAOnAccentFill() {
        for c in Self.cases {
            let r = Self.ratio(c.onAccent, c.accentFill)
            #expect(r >= 4.5, "\(c): onAccent on accentFill = \(r)")
            #expect(c.resolved.hex(.onAccent) == c.onAccent, "\(c): resolver picks the same onAccent")
        }
    }

    // MARK: Graphics accent (rev 2.1, N2 and N3)

    /// The graphics accent (beam, ring arcs, sparklines, selection edge) reaches 3:1 on the
    /// worst-case body and plate in every theme and appearance, for every macOS accent.
    @Test func graphicsAccentReachesThreeToOne() {
        for c in Self.cases {
            let g = c.resolved.hex(.accentGraphic)
            #expect(Self.ratio(g, c.body) >= 3, "\(c): accentGraphic \(QHex.string(g)) on body = \(Self.ratio(g, c.body))")
            #expect(Self.ratio(g, c.plate) >= 3, "\(c): accentGraphic on plate = \(Self.ratio(g, c.plate))")
            // The selection edge is the solid graphics accent.
            #expect(c.resolved.hex(.selectionEdge) == g && c.resolved.opacity(.selectionEdge) == 1)
        }
    }

    /// Why N2 exists: the raw macOS blue is under 3:1 on the worst-case body in both appearances,
    /// and the derived graphics accent fixes it while keeping the hue family.
    @Test func defaultBlueNeedsTheGraphicsAccent() {
        for scheme in QScheme.allCases {
            let c = Case(theme: ThemeRegistry.system, scheme: scheme, accentFill: QSystemAccent.fallback(scheme))
            #expect(Self.ratio(c.accentFill, c.body) < 3, "\(scheme): raw blue already passes")
            let g = c.resolved.hex(.accentGraphic)
            #expect(Self.ratio(g, c.body) >= 3)
            #expect(g & 0xFF > (g >> 16) & 0xFF, "\(scheme): still blue: \(QHex.string(g))")
        }
        // Yellow and graphite, the hardest accents in light appearance.
        for accent: UInt32 in [0xFFCC00, 0x8E8E93] {
            let c = Case(theme: ThemeRegistry.system, scheme: .light, accentFill: accent)
            #expect(Self.ratio(c.resolved.hex(.accentGraphic), c.plate) >= 3, "light \(QHex.string(accent))")
        }
        // Themes whose accent already passes keep it unchanged.
        for theme in [ThemeRegistry.ion, ThemeRegistry.sage] {
            for scheme in QScheme.allCases {
                #expect(ResolvedTheme(theme: theme, scheme: scheme).hex(.accentGraphic) == theme.palette(scheme).accent)
            }
        }
    }

    // MARK: Cross-checks

    /// The worst-case surfaces the resolver reports match the ones computed here.
    @Test func resolverWorstCaseMatchesTheTest() {
        for c in Self.cases {
            #expect(c.resolved.worstCase(.body) == c.body, "\(c) body")
            #expect(c.resolved.worstCase(.plate) == c.plate, "\(c) plate")
            #expect(c.resolved.worstCase(.selection) == c.selection, "\(c) selection")
        }
    }

    /// Production validation agrees: every built-in theme passes.
    @Test func builtInThemesPassValidation() {
        for theme in ThemeRegistry.builtIn {
            #expect(ThemeValidation.violations(theme).isEmpty, "\(theme.id): \(ThemeValidation.violations(theme))")
        }
    }

    /// The figures published in UI-PRD 3.2.4 for `ion` (the PRD rounds plate dark to #23252B; the
    /// tolerance covers that rounding).
    @Test func publishedIonRatios() {
        let d = Case(theme: ThemeRegistry.ion, scheme: .dark, accentFill: ThemeRegistry.ion.dark.accentFill)
        let l = Case(theme: ThemeRegistry.ion, scheme: .light, accentFill: ThemeRegistry.ion.light.accentFill)
        #expect(d.body == 0x3C3D43)
        #expect(l.body == 0xD1D2D5 && l.plate == 0xEAEBEC)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 0.06 }
        #expect(near(Self.ratio(d.raw.textPrimary, d.body), 9.90))
        #expect(near(Self.ratio(d.raw.textTertiary, d.body), 4.76))
        #expect(near(Self.ratio(d.raw.accent, d.body), 4.83))
        #expect(near(Self.ratio(d.raw.textPrimary, d.plate), 14.02))
        #expect(near(Self.ratio(l.raw.textPrimary, l.body), 12.55))
        #expect(near(Self.ratio(l.raw.textTertiary, l.body), 5.00))
        #expect(near(Self.ratio(l.raw.warning, l.body), 4.75))
        #expect(near(Self.ratio(l.raw.line, l.body), 3.27))
        #expect(near(Self.ratio(0xFFFFFF, 0x6A55F5), 4.96))
        #expect(near(Self.ratio(0xFFFFFF, 0x5B47E8), 5.98))
    }

    /// The body opacities are floors: lowering either fails the matrix (UI-PRD 3.2.4).
    @Test func bodyOpacitiesAreFloors() {
        var theme = ThemeRegistry.ion
        theme.dark.bodyOpacity = 0.70
        #expect(!ThemeValidation.violations(theme).isEmpty)
        theme = ThemeRegistry.ion
        theme.light.bodyOpacity = 0.76
        #expect(!ThemeValidation.violations(theme).isEmpty)
    }

    @Test func mathSanity() {
        #expect(Self.ratio(0xFFFFFF, 0x000000) > 20.9)
        #expect(abs(Self.ratio(0x777777, 0xFFFFFF) - QContrast.ratio(0x777777, 0xFFFFFF)) < 1e-12)
        #expect(Self.over(0x0B0D14, 0.8, 0xFFFFFF) == QContrast.composite(0x0B0D14, opacity: 0.8, over: 0xFFFFFF))
    }
}
