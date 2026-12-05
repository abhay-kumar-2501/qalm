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

    /// Two notched displays: the menus read on one display shrink the wings on both (the titles
    /// start at the same offset from each display's left edge); an edge on no display is 0 pt.
    @Test func theMenuEdgeOnAnotherDisplayShrinksTheWingsHereToo() {
        var second = notchedScreen(width: 1470, height: 956, notchMinX: 646, notchWidth: 179, safeTop: 32, band: 33,
                                   origin: CGPoint(x: 1470, y: 0))
        second.id = 2
        second.isMain = false
        h.system.screens = [defaultBuiltIn, second]
        h.system.addStatusItem(x: 1470 + 1400)                  // the second display's bar is on screen
        h.settings.set(.islandDisplay, .all)
        h.system.menuEdge = IslandMenuEdge(maxX: 646 - 69, cgY: 0)   // on the built-in display
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        #expect(h.surfaces.live.count == 2)
        func widths() -> [CGFloat?] { h.surfaces.live.map { liveWingWidth($0.display.mode) } }
        #expect(widths() == [50, 50], "edge on the built-in display")
        h.system.menuEdge = IslandMenuEdge(maxX: 1470 + 646 - 69, cgY: 0)   // on the second display
        h.system.send(.appActivated)
        #expect(widths() == [50, 50], "edge on the second display")
        h.system.menuEdge = IslandMenuEdge(maxX: 9000, cgY: 0)              // on no known display
        h.system.send(.appActivated)
        #expect(widths() == [IslandPlanner.liveWingMinimum, IslandPlanner.liveWingMinimum], "unknown display")
        controller.stop()
    }

    /// Opened from live wings, the neck keeps exactly the wings' reach; 90 pt wings fit inside the
    /// open body (419 pt), so the neck is never clipped by it.
    @Test func theOpenNeckKeepsTheLiveWingsReach() throws {
        h.system.menuEdge = nil
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        let geometry = surface.display.geometry
        let collapsed = geometry.rect(for: surface.display.mode)
        #expect(liveWingWidth(surface.display.mode) != nil)
        surface.events.clicked()
        let open = surface.display.mode
        #expect(open.isExpanded)
        let neck = try #require(geometry.expandedNeck(open))
        #expect(neck.minX == collapsed.minX && neck.maxX == collapsed.maxX, "\(neck) vs \(collapsed)")
        controller.stop()

        let notch = try #require(geometry.notch)
        let widest = IslandMode.wings(IslandWings(left: IslandPlanner.liveWingRange.upperBound,
                                                  right: IslandPlanner.liveWingRange.upperBound, strip: 0))
        let wings = geometry.rect(for: widest)
        let reach = IslandNeck(left: notch.minX - wings.minX, right: wings.maxX - notch.maxX)
        let wide = try #require(geometry.expandedNeck(.expanded(height: 200, neck: reach)))
        #expect(wide.minX == wings.minX && wide.maxX == wings.maxX, "\(wide) vs \(wings)")
    }

    /// Full screen and an auto-hidden bar keep the measured planner: with nothing measured, no
    /// wing at all (live wings are never narrower than 36 pt).
    func expectWithinNotch(_ label: String) throws {
        let notch = try #require(IslandGeometry(screen: defaultBuiltIn).notch)
        let shape = surface.display.geometry.rect(for: surface.display.mode)
        #expect(shape.minX >= notch.minX - 0.5 && shape.maxX <= notch.maxX + 0.5, "\(label): \(surface.display.mode)")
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
        h.system.menuEdge = IslandMenuEdge(maxX: 640, cgY: 0)
        h.system.addStatusItem(x: 830)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent))
        if case .below = surface.display.mode {} else { Issue.record("an urgent notice drops down, got \(surface.display.mode)") }
        controller.stop()
    }
}
