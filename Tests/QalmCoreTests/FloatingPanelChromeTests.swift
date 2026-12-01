import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

@MainActor @Suite struct FloatingPanelChromeTests {
    private func resolved(_ color: NSColor, dark: Bool) -> NSColor {
        var out = NSColor.clear
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB) ?? color
        }
        return out
    }

    @Test func tintUsesThePanelTokenAndItsOpacityPerAppearance() {
        let tint = HUDPanelBackgroundView.tintColor
        let light = resolved(tint, dark: false)
        let dark = resolved(tint, dark: true)
        #expect(abs(light.alphaComponent - HUDMetrics.panelBackgroundOpacity) < 0.001)
        #expect(abs(dark.alphaComponent - HUDMetrics.panelBackgroundOpacityDark) < 0.001)
        let lightHex = HUDTheme.current.palette.panel, darkHex = HUDTheme.current.darkPalette.panel
        #expect(abs(light.redComponent - CGFloat((lightHex >> 16) & 0xFF) / 255) < 0.01)
        #expect(abs(dark.redComponent - CGFloat((darkHex >> 16) & 0xFF) / 255) < 0.01)
    }

    @Test func hudChromeFollowsTheSystemAppearance() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setContent(Text("x"), chrome: .hud)
        #expect(panel.appearance == nil)
        let background = panel.contentView as? HUDPanelBackgroundView
        #expect(background != nil)
        if let background, !background.isOpaqueBackground {
            let effect = background.subviews.compactMap { $0 as? NSVisualEffectView }.first
            #expect(effect?.material == .popover)
            #expect(effect?.appearance == nil)
        }
    }
}
