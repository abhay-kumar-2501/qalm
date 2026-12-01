import AppKit
import SwiftUI
import Testing
@testable import QalmCore

/// The sRGB hex a SwiftUI colour resolves to under the light or dark appearance.
func hex(_ color: Color, dark: Bool) -> UInt32 {
    var out: UInt32 = 0
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        let c = NSColor(color).usingColorSpace(.sRGB)!
        func b(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
        out = b(c.redComponent) << 16 | b(c.greenComponent) << 8 | b(c.blueComponent)
    }
    return out
}

@Suite struct HUDAppearanceResolutionTests {
    /// Spec 5.9 item 11: every token resolves to `palette` under light and `darkPalette` under dark.
    @Test func tokensResolvePerAppearance() {
        for dark in [false, true] {
            let q = HUDHex.palette(dark: dark)
            #expect(hex(HUDColor.canvas, dark: dark) == q.canvas)
            #expect(hex(HUDColor.panel, dark: dark) == q.panel)
            #expect(hex(HUDColor.raised, dark: dark) == q.raised)
            #expect(hex(HUDColor.textPrimary, dark: dark) == q.textPrimary)
            #expect(hex(HUDColor.accent, dark: dark) == q.accent)
            #expect(hex(HUDColor.dusk, dark: dark) == q.dusk)
            #expect(hex(HUDTint.warning.color, dark: dark) == q.warning)
        }
    }
}
