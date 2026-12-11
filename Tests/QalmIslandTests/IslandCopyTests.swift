import AppKit
import SwiftUI
import QalmCore
import Testing
@testable import QalmIsland

/// The Island's wording (the copy pass): the Accessibility ask, the ellipsis rule, and the fixed
/// widths the new words must still fit. Nothing here opens a window or a system prompt.
@MainActor @Suite struct IslandCopyTests {
    // MARK: Accessibility ask

    @Test func theAccessibilityAskIsAQuestionWithAReasonAndTwoButtons() {
        #expect(IslandAccessibility.promptTitle == "Allow Accessibility Access?")
        #expect(IslandAccessibility.promptBody
            == "qalm uses it to see where app menus end, so the Island can show more without covering them.")
        #expect(IslandAccessibility.promptNotNow == "Not Now")
        // The macOS prompt follows "Allow Access…", so it (and only it) ends in an ellipsis.
        #expect(IslandAccessibility.promptAllow == "Allow Access…")
    }

    @Test func thePromptPanelIsTallEnoughForItsBodyAndCentered() {
        let host = NSHostingView(rootView: IslandAccessibilityPromptView(allow: {}, notNow: {}))
        let size = IslandAccessibilityPromptView.panelSize(of: host)
        #expect(size.width == IslandAccessibilityPromptView.width)
        #expect(size.height >= IslandAccessibilityPromptView.minimumHeight)
        // The content's own height at this width never exceeds the panel (nothing is clipped).
        #expect(host.fittingSize.height <= size.height)
        // Title, three body lines at most, and the buttons: a body that wraps past the panel
        // would show up as a fitting height far above this.
        #expect(size.height == 152)
    }

    @Test func theSettingsReasonSaysTheSameThing() {
        #expect(IslandAccessibility.why.hasPrefix("qalm uses Accessibility access to see where app menus end"))
    }

    // MARK: Fixed widths

    @Test func theWingReadoutsStayWithinEightCharacters() {
        for text in [IslandLevels.noVolumeText, "Adapter", "Battery", "Now"] {
            #expect(text.count <= Activity.maxReadoutCharacters)
        }
    }

    /// Estimated width of a small bordered button: the title at 11 pt (with a margin for the
    /// medium weight), 20 pt of padding, and 18 pt more for a symbol.
    private static func width(_ title: String, symbol: Bool) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let text = (title as NSString).size(withAttributes: [.font: font]).width
        return text.rounded(.up) + 20 + (symbol ? 18 : 0)
    }

    /// The narrowest card is the no-notch one (no ear): its width less both paddings.
    private static var room: CGFloat { IslandConstants.pillExpandedWidth - 2 * IslandConstants.expandedPadding }

    @Test func theQuickActionButtonsFitTheCard() {
        let total = Self.width(IslandController.quickTimerTitle, symbol: true)
            + Self.width("Keep awake", symbol: true) + Self.width("Settings", symbol: true) + 2 * 8
        #expect(total <= Self.room)
    }

    @Test func theWaveformButtonsFitTheCard() {
        let allow = Self.width("Allow Live Waveform…", symbol: true) + Self.width("Pause", symbol: true) + 8
        let denied = Self.width("Open System Settings", symbol: false) + Self.width("Try Again", symbol: false)
            + Self.width("Pause", symbol: true) + 2 * 8
        #expect(allow <= Self.room)
        #expect(denied <= Self.room)
    }

    @Test func theTimerButtonsFitTheCard() {
        let total = Self.width("Restart", symbol: true) + Self.width("+1 Min", symbol: true)
            + Self.width("Dismiss", symbol: true) + 2 * 8
        #expect(total <= Self.room)
    }

    // MARK: Ellipsis rule

    @Test func buttonsThatOnlyOpenSomethingHaveNoEllipsis() {
        // "Not Now" ends the ask; it never leads to a further dialog.
        #expect(IslandAccessibility.promptNotNow.hasSuffix("…") == false)
    }
}
