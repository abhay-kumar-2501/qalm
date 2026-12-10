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

/// Round 4: a live activity on a shown menu bar grows equal wings along the bezel; the menus,
/// status items and indicators shrink both, down to the icon-only minimum, and below it the
/// Island stays the notch (never over a menu). Menus that could not be read count as reaching the
/// notch. Only urgent notices drop under the notch; full screen and an auto-hidden bar keep the
/// measured rules.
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

    @Test func withNothingBesideTheNotchEveryLiveActivityGetsTheDefaultWings() throws {
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            let mode = IslandPlanner.liveWings(content, leftSpan: nil, rightSpan: nil)
            try expectPair(mode, content, width: IslandPlanner.liveWingRange, name)
            if case .wings(let wings) = mode { #expect(wings.layout == .split, "\(name): glyph left, live element right") }
        }
    }

    @Test func measuredMenusShrinkBothWingsEquallyToTheLimit() throws {
        let menuSpan = 50 + IslandConstants.peekTopRadius + IslandConstants.occupancyMargin
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            try expectPair(IslandPlanner.liveWings(content, leftSpan: menuSpan, rightSpan: nil), content, width: 50...50, name)
            // Menus past the notch on the right (macOS moved them there) shrink both the same.
            try expectPair(IslandPlanner.liveWings(content, leftSpan: 400, rightSpan: menuSpan), content, width: 50...50, name)
            // Plenty of room: the default width, never wider.
            #expect(IslandPlanner.liveWings(content, leftSpan: 400, rightSpan: nil)
                    == IslandPlanner.liveWings(content, leftSpan: nil, rightSpan: nil), "\(name)")
        }
    }

    @Test func menusNearOrPastTheNotchLeaveOnlyTheNotch() throws {
        let minimum = IslandPlanner.liveWingMinimum
        let exact = minimum + IslandConstants.peekTopRadius + IslandConstants.occupancyMargin
        for (name, face) in IslandSymmetryTests.faces {
            let content = IslandText.wingContent(face)
            try expectPair(IslandPlanner.liveWings(content, leftSpan: exact, rightSpan: nil), content,
                           width: minimum...minimum, "\(name) exactly the minimum")
            for span: CGFloat in [0, 10, 40, exact - 1] {
                #expect(IslandPlanner.liveWings(content, leftSpan: span, rightSpan: nil) == .closed, "\(name) \(span)")
                #expect(IslandPlanner.liveWings(content, leftSpan: nil, rightSpan: span) == .closed, "\(name) right \(span)")
            }
        }
    }

    // MARK: The controller

    /// No Accessibility: the menus cannot be seen, so they count as reaching the notch and no
    /// live activity grows wings over them (its content stays one click away).
    @Test func withoutAccessibilityNoLiveActivityCoversTheMenus() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)                    // room on the right
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")))
        #expect(surface.display.mode == .closed, "keep awake: \(surface.display.mode)")
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        #expect(surface.display.mode == .closed, "timer: \(surface.display.mode)")
        h.activities.post(IslandNeverCoverTests.music)
        #expect(surface.display.mode == .closed, "music: \(surface.display.mode)")
        controller.stop()
    }

    @Test func menusEndingNearTheNotchShrinkTheWingsInTheController() {
        h.system.menuEdge = IslandMenuTitles(maxX: 646 - 69, cgY: 0)   // 69 pt: 50 pt wings after the margin and ear
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        #expect(liveWingWidth(surface.display.mode) == 50, "\(surface.display.mode)")
        h.system.menuEdge = IslandMenuTitles(maxX: 900, cgY: 0)        // the menus run past the notch
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }

    /// Two notched displays: the menus read on one display shrink the wings on both (the titles
    /// start at the same offset from each display's left edge); titles on no display count as
    /// unread: the notch only.
    @Test func theMenuEdgeOnAnotherDisplayShrinksTheWingsHereToo() {
        var second = notchedScreen(width: 1470, height: 956, notchMinX: 646, notchWidth: 179, safeTop: 32, band: 33,
                                   origin: CGPoint(x: 1470, y: 0))
        second.id = 2
        second.isMain = false
        h.system.screens = [defaultBuiltIn, second]
        h.system.addStatusItem(x: 1470 + 1400)                  // the second display's bar is on screen
        h.settings.set(.islandDisplay, .all)
        h.system.menuEdge = IslandMenuTitles(maxX: 646 - 69, cgY: 0)   // on the built-in display
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        #expect(h.surfaces.live.count == 2)
        func widths() -> [CGFloat?] { h.surfaces.live.map { liveWingWidth($0.display.mode) } }
        #expect(widths() == [50, 50], "edge on the built-in display")
        h.system.menuEdge = IslandMenuTitles(maxX: 1470 + 646 - 69, cgY: 0)   // on the second display
        h.system.send(.appActivated)
        #expect(widths() == [50, 50], "edge on the second display")
        h.system.menuEdge = IslandMenuTitles(maxX: 9000, cgY: 0)              // on no known display
        h.system.send(.appActivated)
        #expect(h.surfaces.live.map(\.display.mode) == [.closed, .closed], "unknown display")
        controller.stop()
    }

    /// Opened from live wings (click, then the chevron), the card covers them from the top of the
    /// screen, one width, centered: a pointer resting on a wing stays inside.
    @Test func theCardOpenedFromLiveWingsCoversThemFromTheTop() throws {
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        h.scheduler.advance(by: IslandConstants.bezelSeconds + 0.1)
        let geometry = surface.display.geometry
        let collapsed = geometry.rect(for: surface.display.mode)
        #expect(liveWingWidth(surface.display.mode) != nil)
        surface.events.clicked()
        surface.events.openDetails()
        let open = surface.display.mode
        #expect(open.isExpanded)
        let card = geometry.rect(for: open)
        #expect(card.minX <= collapsed.minX && card.maxX >= collapsed.maxX && card.maxY == collapsed.maxY)
        controller.stop()
    }

    /// Full screen and an auto-hidden bar keep the measured planner: with nothing measured, the
    /// default width on both sides (the one width rule: an unknown side is never 0), symmetric.
    func expectWithinNotch(_ label: String) throws {
        expectSymmetric(surface.display.mode, surface.display.geometry, label)
    }

    @Test func fullScreenKeepsTheMeasuredPlanner() throws {
        h.system.windows = [IslandNeverCoverTests.fullScreenGame]
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        try expectWithinNotch("full screen")
        controller.stop()
    }

    @Test func anAutoHiddenBarKeepsTheMeasuredPlanner() throws {
        h.system.menuBarAutoHides = true
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        try expectWithinNotch("auto-hidden")
        controller.stop()
    }

    @Test func anUrgentNoticeStillDropsUnderTheNotch() {
        h.system.menuEdge = IslandMenuTitles(maxX: 640, cgY: 0)
        h.system.addStatusItem(x: 830)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent))
        if case .below = surface.display.mode {} else { Issue.record("an urgent notice drops down, got \(surface.display.mode)") }
        controller.stop()
    }
}
