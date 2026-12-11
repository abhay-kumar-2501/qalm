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

    @Test func thePromptPanelIsTallEnoughForItsBody() {
        let host = NSHostingView(rootView: IslandAccessibilityPromptView(allow: {}, notNow: {}))
        let size = IslandAccessibilityPromptView.panelSize(of: host)
        #expect(size.width == IslandAccessibilityPromptView.width)
        #expect(size.height >= IslandAccessibilityPromptView.minimumHeight)
        // The content's own height at this width never exceeds the panel (nothing is clipped).
        #expect(host.fittingSize.height <= size.height)
        // Title, a few body lines and the buttons: far taller would mean the body wrapped badly.
        #expect((120.0...200.0).contains(size.height))
    }

    @Test func thePromptPanelIsCenteredOnTheNotchAndUnderIt() throws {
        let size = CGSize(width: IslandAccessibilityPromptView.width, height: 150)
        let notched = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(notched.notch)
        let frame = IslandAccessibilityPromptView.panelFrame(on: notched, size: size)
        #expect(abs(frame.midX - notch.midX) < 0.001)
        #expect(frame.maxY <= notch.minY)
        // Without a notch it is centered on the display.
        let plain = IslandGeometry(screen: plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        #expect(plain.notch == nil)
        let plainFrame = IslandAccessibilityPromptView.panelFrame(on: plain, size: size)
        #expect(abs(plainFrame.midX - plain.frame.midX) < 0.001)
    }

    @Test func theSettingsReasonSaysTheSameThing() {
        #expect(IslandAccessibility.why.hasPrefix("qalm uses Accessibility access to see where app menus end"))
    }

    // MARK: Fixed widths

    @Test func theWingReadoutsStayWithinEightCharacters() {
        for text in [IslandLevels.noVolumeText, IslandPowerSource.adapterWingText] {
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
            + Self.width("Keep awake", symbol: true) + Self.width("Settings…", symbol: true) + 2 * 8
        #expect(total <= Self.room)
    }

    @Test func theWaveformButtonsFitTheCard() {
        let allow = Self.width(IslandContentModel.allowWaveformTitle, symbol: true) + Self.width("Pause", symbol: true) + 8
        let denied = Self.width(IslandContentModel.openSettingsTitle, symbol: false) + Self.width(IslandContentModel.tryAgainTitle, symbol: false)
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

    @Test func onlyButtonsThatLeadToAnotherDialogEndInAnEllipsis() {
        // A macOS permission prompt follows these two.
        #expect(IslandContentModel.allowWaveformTitle.hasSuffix("…"))
        #expect(IslandAccessibility.promptAllow.hasSuffix("…"))
        // These only open System Settings, a file, or end the ask: no ellipsis.
        let noEllipsis = [
            IslandContentModel.openSettingsTitle, IslandContentModel.tryAgainTitle, IslandAccessibility.promptNotNow,
            LoginItemToggle.openSettingsTitle,
            SettingsFileNotice.blocked(file: URL(fileURLWithPath: "/x")) { _ in }.actions.first?.title,
            SettingsDamageNotice.make(backup: URL(fileURLWithPath: "/x")) { _ in }.actions.first?.title,
        ]
        #expect(noEllipsis.count == 6)
        for title in noEllipsis {
            #expect(title != nil && title?.hasSuffix("…") == false)
        }
    }
}
