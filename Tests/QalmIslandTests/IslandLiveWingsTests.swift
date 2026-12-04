import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The width of a live activity's wings when they are an equal pair along the bezel (nil for any
/// other shape: closed, under the notch, open or an uneven pair).
func liveWingWidth(_ mode: IslandMode) -> CGFloat? {
    guard case .wings(let wings) = mode, abs(wings.left - wings.right) <= 1, wings.leftEar == wings.rightEar,
          wings.leftEar == IslandConstants.peekTopRadius else { return nil }
    return wings.left
}

/// Round 4 (the user's correction): a live activity on a shown menu bar always grows equal wings
/// along the bezel; measured menus only shrink both, down to the icon-only minimum. Only urgent
/// notices drop under the notch; full screen and an auto-hidden bar keep the measured rules.
@MainActor @Suite struct IslandLiveWingsTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }

    /// Equal, centered wings on the 1470 pt MacBook Air (notch 646 to 825), every piece fitting.
    func expectPair(_ mode: IslandMode, _ content: IslandWingContent, width: ClosedRange<CGFloat>, _ label: String) throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        guard case .wings(let wings) = mode, let side = liveWingWidth(mode) else {
            Issue.record("\(label): expected equal wings, got \(mode)")
            return
        }
        #expect(width.contains(side), "\(label): \(side)")
        let rect = geometry.rect(for: mode)
        #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 1, "\(label): centered")
        #expect(rect.height == notch.height + wings.strip, "\(label): along the bezel")
        #expect(wings.left - 2 * wings.padding >= content.leadingWidth(glyphSize: wings.glyphSize) - 0.5, "\(label)")
        if wings.layout == .split {
            #expect(wings.right - 2 * wings.padding >= content.trailingWidth(compact: wings.compact) - 0.5, "\(label)")
        } else {
            #expect(wings.layout == .symbol(onLeft: true), "\(label): \(wings.layout)")
        }
        #expect(wings.padding >= IslandConstants.minimumTightPadding, "\(label)")
    }

    @Test func withoutAccessibilityEveryLiveActivityGetsTheDefaultWings() throws {
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            let mode = IslandPlanner.liveWings(content, menuSpan: nil)
            try expectPair(mode, content, width: IslandPlanner.liveWingRange, name)
            if case .wings(let wings) = mode { #expect(wings.layout == .split, "\(name): glyph left, live element right") }
        }
    }

    @Test func measuredMenusShrinkBothWingsEquallyToTheLimit() throws {
        let menuSpan = 50 + IslandConstants.peekTopRadius + IslandConstants.occupancyMargin
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            try expectPair(IslandPlanner.liveWings(content, menuSpan: menuSpan), content, width: 50...50, name)
            // Plenty of room: the default width, never wider.
            #expect(IslandPlanner.liveWings(content, menuSpan: 400) == IslandPlanner.liveWings(content, menuSpan: nil), "\(name)")
        }
    }

    @Test func menusAtOrPastTheNotchClampBothWingsAtTheMinimum() throws {
        let minimum = IslandPlanner.liveWingMinimum
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            for span: CGFloat in [0, 10, 40] {
                try expectPair(IslandPlanner.liveWings(content, menuSpan: span), content, width: minimum...minimum, "\(name) \(span)")
            }
        }
    }

    // MARK: The controller

    @Test func noAccessibilityShowsEveryLiveActivityBesideTheNotch() {
        h.system.accessibilityTrusted = false
        h.system.menuEdge = nil
        h.system.addStatusItem(x: 825 + 20)                     // qalm's readout right beside the notch
        let controller = h.makeController()
        controller.start()
        func check(_ label: String) {
            let side = liveWingWidth(surface.display.mode)
            #expect(side.map(IslandPlanner.liveWingRange.contains) == true, "\(label): \(surface.display.mode)")
        }
        h.activities.post(islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")))
        check("keep awake")
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        check("timer")
        h.activities.post(IslandNeverCoverTests.music)
        check("music")
        controller.stop()
    }

    @Test func menusEndingNearTheNotchShrinkTheWingsInTheController() {
        h.system.menuEdge = IslandMenuEdge(maxX: 646 - 69, cgY: 0)   // 69 pt: 50 pt wings after the margin and ear
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        #expect(liveWingWidth(surface.display.mode) == 50, "\(surface.display.mode)")
        h.system.menuEdge = IslandMenuEdge(maxX: 900, cgY: 0)        // the menus run past the notch
        h.system.send(.appActivated)
        #expect(liveWingWidth(surface.display.mode) == IslandPlanner.liveWingMinimum, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func anUrgentNoticeStillDropsUnderTheNotch() {
        h.system.menuEdge = IslandMenuEdge(maxX: 640, cgY: 0)
        h.system.addStatusItem(x: 830)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent))
        if case .below = surface.display.mode {} else { Issue.record("an urgent notice drops down, got \(surface.display.mode)") }
        controller.stop()
    }
}
