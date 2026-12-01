import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

@MainActor @Suite struct FloatingPanelChromeTests {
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
