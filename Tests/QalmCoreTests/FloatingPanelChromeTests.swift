import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

private final class NonKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

@MainActor @Suite struct FloatingPanelChromeTests {
    @Test func aBackgroundPanelThatCannotBeKeyDoesNotKeepFocusInQalm() {
        _ = NSApplication.shared
        let closing = FloatingPanel(size: NSSize(width: 200, height: 100))
        let background = NonKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        closing.orderFrontRegardless()
        background.orderFrontRegardless()
        #expect(!SystemPanelFocusHost.takesFocus(among: [closing, background], excluding: closing))
        [closing, background].forEach { $0.close() }
    }

    @Test func setContentWrapsTheHostingViewInGlassAndFollowsTheSystemAppearance() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setContent(Text("x"))
        #expect(panel.appearance == nil)
        #expect(GlassBackground.isGlassBackground(panel.contentView))
        #expect(panel.hostingView != nil)
        if let host = panel.hostingView, let background = panel.contentView {
            #expect(host.isDescendant(of: background))
        }
    }

    @Test func settingNilContentClearsIt() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        panel.setContent(Text("x"))
        #expect(panel.hostingView != nil)
        panel.setContent(nil as Text?)
        #expect(panel.hostingView == nil)
        #expect(!GlassBackground.isGlassBackground(panel.contentView))
    }
}
