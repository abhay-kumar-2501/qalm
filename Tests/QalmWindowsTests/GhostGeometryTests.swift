import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@Suite struct GhostGeometryTests {
    /// AX ↔ Cocoa on the three screen layouts of MVP §5.3: every display's frame and visible frame
    /// survive the round trip and agree with the snapper's own `ScreenGeometry.flip`.
    @Test func axAndCocoaAgreeOnEveryLayout() {
        for (name, screens) in Layouts.all {
            let primaryHeight = screens[0].frame.height
            for (cocoa, ax) in zip(screens, ScreenGeometry.axScreens(screens)) {
                #expect(GhostGeometry.cocoaRect(fromAX: ax.frame, primaryHeight: primaryHeight) == cocoa.frame, "\(name)")
                #expect(GhostGeometry.cocoaRect(fromAX: ax.visibleFrame, primaryHeight: primaryHeight) == cocoa.visibleFrame,
                        "\(name)")
                #expect(GhostGeometry.axRect(fromCocoa: cocoa.visibleFrame, primaryHeight: primaryHeight) == ax.visibleFrame,
                        "\(name)")
            }
        }
    }

    @Test func knownValuesOnTheBuiltInDisplay() {
        // Left half below the 37 pt notch menu bar, Dock 70 pt.
        let ax = rect(0, 37, 735, 849)
        #expect(GhostGeometry.cocoaRect(fromAX: ax, primaryHeight: 956) == rect(0, 70, 735, 849))
        // A window on the display above (negative AX y) lands above the primary in Cocoa.
        #expect(GhostGeometry.cocoaRect(fromAX: rect(-204, -1056, 960, 1056), primaryHeight: 982)
                == rect(-204, 982, 960, 1056))
    }

    @Test func sameDisplayPanelIsTheUnionPlusPaddingClippedToTheDisplay() throws {
        for (name, screens) in Layouts.all {
            let ax = ScreenGeometry.axScreens(screens)
            let visible = ax[0].visibleFrame
            let from = SnapGeometry.centered(CGSize(width: 600, height: 400), in: visible)
            let to = SnapGeometry.frame(for: .rightHalf, window: from, visible: visible)
            let plan = try #require(GhostGeometry.plan(from: from, to: to, screens: screens), "\(name)")
            let h = screens[0].frame.height
            #expect(plan.screenIndex == 0)
            #expect(plan.enteredFrom == nil)
            let expected = from.union(to).insetBy(dx: -16, dy: -16).intersection(ax[0].frame)
            #expect(plan.panelFrame == GhostGeometry.cocoaRect(fromAX: expected, primaryHeight: h), "\(name)")
            // The shapes in panel coordinates map back to the window frames.
            let start = try #require(plan.start)
            #expect(start.offsetBy(dx: plan.panelFrame.minX, dy: plan.panelFrame.minY)
                    == GhostGeometry.cocoaRect(fromAX: from, primaryHeight: h))
            #expect(plan.end.offsetBy(dx: plan.panelFrame.minX, dy: plan.panelFrame.minY)
                    == GhostGeometry.cocoaRect(fromAX: to, primaryHeight: h))
            #expect(screens[0].frame.contains(plan.panelFrame), "\(name)")
        }
    }

    @Test func movingToTheExternalOnTheRightGrowsFromItsLeftEdge() throws {
        let screens = Layouts.sideBySide
        let ax = ScreenGeometry.axScreens(screens)
        let from = rect(0, 37, 735, 849)
        let to = SnapGeometry.moved(from, from: ax[0].visibleFrame, to: ax[1].visibleFrame)
        let plan = try #require(GhostGeometry.plan(from: from, to: to, screens: screens))
        #expect(plan.screenIndex == 1)
        #expect(plan.enteredFrom == .left)
        // Drawn on the destination display only.
        #expect(screens[1].frame.contains(plan.panelFrame))
        let start = try #require(plan.start).offsetBy(dx: plan.panelFrame.minX, dy: plan.panelFrame.minY)
        let sliver = GhostGeometry.cocoaRect(fromAX: rect(ax[1].frame.minX, to.minY, GhostGeometry.edgeSliver, to.height),
                                             primaryHeight: 956)
        #expect(start == sliver)
        // Back again: from the right edge of the built-in display.
        let back = try #require(GhostGeometry.plan(from: to, to: from, screens: screens))
        #expect(back.screenIndex == 0)
        #expect(back.enteredFrom == .right)
        #expect(screens[0].frame.contains(back.panelFrame))
    }

    @Test func movingToTheDisplayAboveGrowsFromItsBottomEdge() throws {
        let screens = Layouts.stacked
        let ax = ScreenGeometry.axScreens(screens)
        let from = SnapGeometry.frame(for: .maximize, window: .zero, visible: ax[0].visibleFrame)
        let to = SnapGeometry.moved(from, from: ax[0].visibleFrame, to: ax[1].visibleFrame)
        let plan = try #require(GhostGeometry.plan(from: from, to: to, screens: screens))
        #expect(plan.screenIndex == 1)
        #expect(plan.enteredFrom == .bottom)
        #expect(screens[1].frame.contains(plan.panelFrame))
        let down = try #require(GhostGeometry.plan(from: to, to: from, screens: screens))
        #expect(down.enteredFrom == .top)
    }

    @Test func noTravelWithoutAPreSnapFrameOrUnderReduceMotion() throws {
        let to = rect(0, 37, 735, 849)
        let a = try #require(GhostGeometry.plan(from: nil, to: to, screens: Layouts.single))
        #expect(a.start == nil)
        let b = try #require(GhostGeometry.plan(from: rect(100, 100, 800, 600), to: to, screens: Layouts.single, travel: false))
        #expect(b.start == nil)
        // The outline sits at the destination.
        #expect(b.end.offsetBy(dx: b.panelFrame.minX, dy: b.panelFrame.minY) == rect(0, 70, 735, 849))
        // A frame that did not change: no travel either.
        let c = try #require(GhostGeometry.plan(from: to, to: to, screens: Layouts.single))
        #expect(c.start == nil)
        #expect(GhostGeometry.plan(from: nil, to: to, screens: []) == nil)
    }

    @Test func sizeTextAndStagger() {
        #expect(GhostGeometry.sizeText(rect(0, 0, 960, 1080)) == "960 × 1080")
        #expect(GhostGeometry.sizeText(rect(0, 0, 734.6, 849.2)) == "735 × 849")
        #expect(GhostGeometry.staggerDelay(index: 0) == 0)
        #expect(abs((GhostGeometry.staggerDelay(index: 3) ?? 0) - 0.06) < 1e-9)
        #expect(GhostGeometry.staggerDelay(index: 11) != nil)
        #expect(GhostGeometry.staggerDelay(index: 12) == nil)
    }

    @Test func timingStaysUnderTheBudget() {
        #expect(SnapGhost.totalDuration < 0.65)
        #expect(SnapGhost.reducedDuration == 0.18)
        #expect(SnapGhost.mass == 1 && SnapGhost.stiffness == 420 && SnapGhost.damping == 34)
    }
}

/// The ghost is decoration: it never becomes key and no point of it takes a click.
@MainActor @Suite struct SnapGhostPanelTests {
    @Test func ghostNeverReceivesClicks() throws {
        let panel = SnapGhostPanel()
        #expect(panel.ignoresMouseEvents)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.level == .statusBar)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.collectionBehavior.contains(.transient))
        #expect(panel.collectionBehavior.contains(.ignoresCycle))
        #expect(!panel.hasShadow)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        // Pixel grid over a ghost-sized panel: nothing is hit-testable.
        panel.setFrame(rect(0, 0, 400, 300), display: false)
        let view = try #require(panel.ghostView)
        view.frame = rect(0, 0, 400, 300)
        view.setSizeLabel("960 × 1080", centredIn: rect(16, 16, 368, 268))
        #expect(!view.capsule.isHidden)
        for x in stride(from: 0.0, through: 400, by: 10) {
            for y in stride(from: 0.0, through: 300, by: 10) {
                #expect(view.hitTest(CGPoint(x: x, y: y)) == nil)
            }
        }
    }

    @Test func sizeCapsuleHidesWhenTheGhostIsTooSmallOrNoLabel() throws {
        let view = SnapGhostPanel().ghostView!
        view.setSizeLabel("960 × 1080", centredIn: rect(0, 0, 40, 20))
        #expect(view.capsule.isHidden)
        view.setSizeLabel(nil, centredIn: rect(0, 0, 400, 300))
        #expect(view.capsule.isHidden)
    }

    @Test func roundedPathUsesTheSpecRadius() {
        let path = SnapGhost.path(rect(0, 0, 200, 100))
        #expect(path.boundingBox == rect(0, 0, 200, 100))
        // Tiny rects clamp the radius instead of failing.
        #expect(SnapGhost.path(rect(0, 0, 8, 8)).boundingBox == rect(0, 0, 8, 8))
    }

    /// A delayed ghost with nothing to draw (no screens, so no plan) must not keep its borrowed panel.
    @MainActor @Test func aDelayedGhostWithNoPlanReleasesItsPanel() async {
        _ = NSApplication.shared
        let ghost = SnapGhost(screens: FakeScreens([]), showsSizeLabel: { false }, reduceMotion: { false })
        ghost.show(from: nil, to: rect(0, 0, 100, 100), delay: 0.001)
        #expect(ghost.borrowedCount == 1)
        let deadline = ContinuousClock.now + .seconds(5)
        while ghost.borrowedCount > 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(ghost.borrowedCount == 0)
    }
}
