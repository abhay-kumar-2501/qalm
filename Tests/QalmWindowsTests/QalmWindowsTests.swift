import CoreGraphics
import Testing
@testable import QalmWindows

// Frame arithmetic: coordinate conversion, every snap action over three screen layouts,
// anchoring, display moves and the half-width cycle.

@Suite struct CoordinateConversionTests {
    @Test func primaryVisibleFrameFlipsBelowNotchMenuBar() {
        let ax = ScreenGeometry.axScreens(Layouts.single)
        #expect(ax[0].frame == rect(0, 0, 1470, 956))
        // 37 pt notch menu bar on top, 70 pt Dock at the bottom.
        #expect(ax[0].visibleFrame == rect(0, 37, 1470, 849))
    }

    @Test func externalRightLowerThanPrimary() {
        let ax = ScreenGeometry.axScreens(Layouts.sideBySide)
        #expect(ax[1].frame == rect(1470, -284, 2560, 1440))
        #expect(ax[1].visibleFrame == rect(1470, -260, 2560, 1416))
    }

    @Test func externalAboveHasNegativeAXY() {
        let ax = ScreenGeometry.axScreens(Layouts.stacked)
        #expect(ax[0].visibleFrame == rect(80, 38, 1432, 944))     // Dock on the left
        #expect(ax[1].frame == rect(-204, -1080, 1920, 1080))
        #expect(ax[1].visibleFrame == rect(-204, -1056, 1920, 1056))
    }

    @Test func flipIsItsOwnInverse() {
        let primary = Layouts.builtIn.frame
        for r in [rect(10, 20, 300, 400), rect(-500, 1200, 800, 600), rect(1470, -200, 2560, 1440)] {
            #expect(ScreenGeometry.flip(ScreenGeometry.flip(r, primaryFrame: primary), primaryFrame: primary) == r)
        }
    }

    @Test func noScreensGivesNoAXScreens() {
        #expect(ScreenGeometry.axScreens([]).isEmpty)
    }
}

@Suite struct ScreenLookupTests {
    let screens = ScreenGeometry.axScreens(Layouts.sideBySide)

    @Test func windowCentreDecidesScreen() {
        #expect(ScreenGeometry.screenIndex(for: rect(100, 100, 400, 300), in: screens) == 0)
        #expect(ScreenGeometry.screenIndex(for: rect(2000, 0, 400, 300), in: screens) == 1)
        // Straddling: centre at x 1520 is on the external display.
        #expect(ScreenGeometry.screenIndex(for: rect(1270, 100, 500, 300), in: screens) == 1)
        // Centre exactly on the shared edge belongs to the right-hand screen.
        #expect(ScreenGeometry.screenIndex(for: rect(1370, 100, 200, 300), in: screens) == 1)
    }

    @Test func centreOffScreenFallsBackToLargestOverlap() {
        // Centre is below the built-in display (y 1000) but most of the window overlaps it.
        #expect(ScreenGeometry.screenIndex(for: rect(100, 800, 600, 400), in: screens) == 0)
    }

    @Test func entirelyOffScreenFallsBackToNearest() {
        #expect(ScreenGeometry.screenIndex(for: rect(5000, 0, 100, 100), in: screens) == 1)
        #expect(ScreenGeometry.screenIndex(for: rect(-3000, 300, 100, 100), in: screens) == 0)
        #expect(ScreenGeometry.screenIndex(for: rect(0, 0, 10, 10), in: []) == nil)
    }

    @Test func displayOrderAndNeighbours() {
        #expect(ScreenGeometry.neighbour(of: 0, offset: 1, in: screens) == 1)
        #expect(ScreenGeometry.neighbour(of: 1, offset: 1, in: screens) == 0)   // wraps
        #expect(ScreenGeometry.neighbour(of: 0, offset: -1, in: screens) == 1)
        let single = ScreenGeometry.axScreens(Layouts.single)
        #expect(ScreenGeometry.neighbour(of: 0, offset: 1, in: single) == nil)
        // Stacked: the display above starts further left, so it comes first.
        let stacked = ScreenGeometry.axScreens(Layouts.stacked)
        #expect(ScreenGeometry.displayOrder(stacked) == [1, 0])
    }

    @Test func threeDisplaysOrderLeftToRight() {
        let left = ScreenInfo(frame: rect(-1920, 0, 1920, 1080), visibleFrame: rect(-1920, 0, 1920, 1056))
        let ax = ScreenGeometry.axScreens([Layouts.builtIn, Layouts.externalRight, left])
        #expect(ScreenGeometry.displayOrder(ax) == [2, 0, 1])
        #expect(ScreenGeometry.neighbour(of: 0, offset: 1, in: ax) == 1)
        #expect(ScreenGeometry.neighbour(of: 0, offset: -1, in: ax) == 2)
        #expect(ScreenGeometry.neighbour(of: 1, offset: 1, in: ax) == 2)
    }
}

@Suite struct SnapFrameTests {
    let window = rect(200, 200, 800, 600)

    func frame(_ action: SnapAction, _ visible: CGRect, step: Int = 0) -> CGRect {
        SnapGeometry.frame(for: action, step: step, window: window, visible: visible)
    }

    /// Single built-in display, notch menu bar and bottom Dock.
    @Test func everyActionOnBuiltIn() {
        let v = rect(0, 37, 1470, 849)
        let expected: [SnapAction: CGRect] = [
            .leftHalf: rect(0, 37, 735, 849), .rightHalf: rect(735, 37, 735, 849),
            .topHalf: rect(0, 37, 1470, 425), .bottomHalf: rect(0, 462, 1470, 424),
            .topLeft: rect(0, 37, 735, 425), .topRight: rect(735, 37, 735, 425),
            .bottomLeft: rect(0, 462, 735, 424), .bottomRight: rect(735, 462, 735, 424),
            .firstThird: rect(0, 37, 490, 849), .centerThird: rect(490, 37, 490, 849),
            .lastThird: rect(980, 37, 490, 849),
            .maximize: v, .center: rect(335, 162, 800, 600),
        ]
        for (action, r) in expected { #expect(frame(action, v) == r, "\(action)") }
    }

    /// External display to the right (negative AX y on top).
    @Test func everyActionOnExternalRight() {
        let v = ScreenGeometry.axScreens(Layouts.sideBySide)[1].visibleFrame
        let expected: [SnapAction: CGRect] = [
            .leftHalf: rect(1470, -260, 1280, 1416), .rightHalf: rect(2750, -260, 1280, 1416),
            .topHalf: rect(1470, -260, 2560, 708), .bottomHalf: rect(1470, 448, 2560, 708),
            .topLeft: rect(1470, -260, 1280, 708), .topRight: rect(2750, -260, 1280, 708),
            .bottomLeft: rect(1470, 448, 1280, 708), .bottomRight: rect(2750, 448, 1280, 708),
            .firstThird: rect(1470, -260, 853, 1416), .centerThird: rect(2323, -260, 854, 1416),
            .lastThird: rect(3177, -260, 853, 1416),
            .maximize: v, .center: rect(2350, 148, 800, 600),
        ]
        for (action, r) in expected { #expect(frame(action, v) == r, "\(action)") }
    }

    /// External display above the built-in one (different scale), and the built-in display
    /// with the Dock on the left.
    @Test func everyActionOnStackedLayout() {
        let ax = ScreenGeometry.axScreens(Layouts.stacked)
        let top = ax[1].visibleFrame
        let expectedTop: [SnapAction: CGRect] = [
            .leftHalf: rect(-204, -1056, 960, 1056), .rightHalf: rect(756, -1056, 960, 1056),
            .topHalf: rect(-204, -1056, 1920, 528), .bottomHalf: rect(-204, -528, 1920, 528),
            .topLeft: rect(-204, -1056, 960, 528), .topRight: rect(756, -1056, 960, 528),
            .bottomLeft: rect(-204, -528, 960, 528), .bottomRight: rect(756, -528, 960, 528),
            .firstThird: rect(-204, -1056, 640, 1056), .centerThird: rect(436, -1056, 640, 1056),
            .lastThird: rect(1076, -1056, 640, 1056),
            .maximize: top, .center: rect(356, -828, 800, 600),
        ]
        for (action, r) in expectedTop { #expect(frame(action, top) == r, "top \(action)") }

        let bottom = ax[0].visibleFrame        // (80, 38, 1432, 944): Dock on the left
        let expectedBottom: [SnapAction: CGRect] = [
            .leftHalf: rect(80, 38, 716, 944), .rightHalf: rect(796, 38, 716, 944),
            .topHalf: rect(80, 38, 1432, 472), .bottomHalf: rect(80, 510, 1432, 472),
            .topLeft: rect(80, 38, 716, 472), .bottomRight: rect(796, 510, 716, 472),
            .firstThird: rect(80, 38, 477, 944), .centerThird: rect(557, 38, 478, 944),
            .lastThird: rect(1035, 38, 477, 944),
            .maximize: bottom, .center: rect(396, 210, 800, 600),
        ]
        for (action, r) in expectedBottom { #expect(frame(action, bottom) == r, "bottom \(action)") }
    }

    /// Every placement on every screen of every layout stays inside the visible frame, and the
    /// tiles of each family cover it exactly with shared edges.
    @Test(arguments: Layouts.all.map(\.name))
    func tilesCoverVisibleFrame(layout: String) {
        let screens = Layouts.all.first { $0.name == layout }!.screens
        for screen in ScreenGeometry.axScreens(screens) {
            let v = screen.visibleFrame
            for action in SnapAction.allCases where action.displayOffset == nil {
                let r = frame(action, v)
                #expect(v.contains(r), "\(layout) \(action) \(r) outside \(v)")
                #expect(r.width > 0 && r.height > 0)
            }
            #expect(frame(.leftHalf, v).maxX == frame(.rightHalf, v).minX)
            #expect(frame(.topHalf, v).maxY == frame(.bottomHalf, v).minY)
            #expect(frame(.firstThird, v).maxX == frame(.centerThird, v).minX)
            #expect(frame(.centerThird, v).maxX == frame(.lastThird, v).minX)
            #expect(frame(.lastThird, v).maxX == v.maxX)
            let quarters = [SnapAction.topLeft, .topRight, .bottomLeft, .bottomRight].map { frame($0, v) }
            #expect(quarters.reduce(0) { $0 + $1.width * $1.height } == v.width * v.height)
        }
    }

    @Test func autoHiddenMenuBarUsesFullHeight() {
        // With the menu bar and Dock set to auto-hide, visibleFrame equals the frame.
        let screen = ScreenInfo(frame: rect(0, 0, 1470, 956), visibleFrame: rect(0, 0, 1470, 956))
        let v = ScreenGeometry.axScreens([screen])[0].visibleFrame
        #expect(frame(.leftHalf, v) == rect(0, 0, 735, 956))
        #expect(frame(.maximize, v) == rect(0, 0, 1470, 956))
    }

    @Test func portraitScreenUsesRowsForThirds() {
        let v = rect(0, 25, 1080, 1895)
        #expect(frame(.firstThird, v) == rect(0, 25, 1080, 632))
        #expect(frame(.centerThird, v) == rect(0, 657, 1080, 631))
        #expect(frame(.lastThird, v) == rect(0, 1288, 1080, 632))
    }

    @Test func halfCycleWidths() {
        let v = rect(0, 37, 1470, 849)
        #expect(frame(.leftHalf, v, step: 1) == rect(0, 37, 980, 849))
        #expect(frame(.leftHalf, v, step: 2) == rect(0, 37, 490, 849))
        #expect(frame(.leftHalf, v, step: 3) == rect(0, 37, 735, 849))
        #expect(frame(.rightHalf, v, step: 1) == rect(490, 37, 980, 849))
        #expect(frame(.rightHalf, v, step: 2) == rect(980, 37, 490, 849))
        // Top and bottom are always the half, whatever the step (spec 2.6).
        #expect(frame(.topHalf, v, step: 1) == rect(0, 37, 1470, 425))
        #expect(frame(.bottomHalf, v, step: 2) == rect(0, 462, 1470, 424))
    }

    @Test func centerClampsOversizedWindow() {
        let v = rect(0, 37, 1470, 849)
        let big = SnapGeometry.frame(for: .center, window: rect(0, 0, 2000, 1200), visible: v)
        #expect(big == v)
    }

    @Test func fractionalVisibleFrameKeepsOuterEdges() {
        let v = rect(0.5, 24.5, 1001, 700.5)
        #expect(frame(.rightHalf, v).maxX == v.maxX)
        #expect(frame(.leftHalf, v).minX == v.minX)
        #expect(frame(.bottomHalf, v).maxY == v.maxY)
    }
}

@Suite struct AnchorTests {
    let v = rect(0, 37, 1470, 849)

    @Test func minimumWidthKeepsRightEdge() {
        let target = rect(735, 37, 735, 849)
        let o = SnapGeometry.anchoredOrigin(target: target, actualSize: CGSize(width: 900, height: 849), visible: v)
        #expect(o == CGPoint(x: 570, y: 37))
    }

    @Test func minimumWidthKeepsLeftEdge() {
        let o = SnapGeometry.anchoredOrigin(target: rect(0, 37, 735, 849),
                                            actualSize: CGSize(width: 900, height: 849), visible: v)
        #expect(o == CGPoint(x: 0, y: 37))
    }

    @Test func cellRoundedTerminalStaysOnBottomRight() {
        let target = rect(735, 462, 735, 424)
        let o = SnapGeometry.anchoredOrigin(target: target, actualSize: CGSize(width: 729, height: 420), visible: v)
        #expect(o == CGPoint(x: 741, y: 466))
        #expect(o.x + 729 == v.maxX && o.y + 420 == v.maxY)
    }

    @Test func middleThirdKeepsCentre() {
        let o = SnapGeometry.anchoredOrigin(target: rect(490, 37, 490, 849),
                                            actualSize: CGSize(width: 600, height: 849), visible: v)
        #expect(o == CGPoint(x: 435, y: 37))
    }

    @Test func largerThanScreenPinsTopLeft() {
        let o = SnapGeometry.anchoredOrigin(target: rect(735, 462, 735, 424),
                                            actualSize: CGSize(width: 1600, height: 1000), visible: v)
        #expect(o == CGPoint(x: 0, y: 37))
    }

    @Test func neverOverflowsVisibleFrame() {
        let o = SnapGeometry.anchoredOrigin(target: rect(1000, 500, 300, 300),
                                            actualSize: CGSize(width: 700, height: 500), visible: v)
        #expect(o.x + 700 <= v.maxX && o.y + 500 <= v.maxY && o.x >= v.minX && o.y >= v.minY)
    }
}

@Suite struct DisplayMoveTests {
    let ax = ScreenGeometry.axScreens(Layouts.sideBySide)

    @Test func leftHalfStaysLeftHalfOnBiggerDisplay() {
        let moved = SnapGeometry.moved(rect(0, 37, 735, 849), from: ax[0].visibleFrame, to: ax[1].visibleFrame)
        #expect(moved == rect(1470, -260, 1280, 1416))
    }

    @Test func keepsRelativePositionAndSize() {
        // A window at 25% / 25% taking 50% x 50% of the built-in visible frame.
        let source = ax[0].visibleFrame
        let w = rect(source.minX + 367.5, source.minY + 212.25, 735, 424.5)
        let moved = SnapGeometry.moved(w, from: source, to: ax[1].visibleFrame)
        #expect(moved == rect(1470 + 640, -260 + 354, 1280, 708))
    }

    @Test func backToSmallerDisplayFits() {
        let moved = SnapGeometry.moved(rect(2750, -260, 1280, 1416), from: ax[1].visibleFrame, to: ax[0].visibleFrame)
        #expect(moved == rect(735, 37, 735, 849))
    }

    @Test func oversizedWindowIsClampedInside() {
        let moved = SnapGeometry.moved(rect(-100, 0, 1700, 1000), from: ax[0].visibleFrame, to: ax[1].visibleFrame)
        #expect(ax[1].visibleFrame.contains(moved))
    }

    @Test func stackedLayoutMoveUp() {
        let s = ScreenGeometry.axScreens(Layouts.stacked)
        let moved = SnapGeometry.moved(rect(80, 38, 716, 944), from: s[0].visibleFrame, to: s[1].visibleFrame)
        #expect(moved == rect(-204, -1056, 960, 1056))
    }
}

@Suite struct CycleStepTests {
    let f = rect(0, 37, 735, 849)

    @Test func repeatsAdvance() {
        #expect(SnapGeometry.cycleStep(action: .leftHalf, previous: nil, current: f) == 0)
        #expect(SnapGeometry.cycleStep(action: .leftHalf, previous: (.leftHalf, 0, f), current: f) == 1)
        #expect(SnapGeometry.cycleStep(action: .leftHalf, previous: (.leftHalf, 2, f), current: f) == 0)
    }

    @Test func otherKeyOrMovedWindowRestarts() {
        #expect(SnapGeometry.cycleStep(action: .rightHalf, previous: (.leftHalf, 0, f), current: f) == 0)
        #expect(SnapGeometry.cycleStep(action: .leftHalf, previous: (.leftHalf, 0, f),
                                       current: f.offsetBy(dx: 40, dy: 0)) == 0)
        #expect(SnapGeometry.cycleStep(action: .maximize, previous: (.maximize, 0, f), current: f) == 0)
        #expect(SnapGeometry.cycleStep(action: .topHalf, previous: (.topHalf, 0, f), current: f) == 0)
        #expect(SnapGeometry.cycleStep(action: .bottomHalf, previous: (.bottomHalf, 1, f), current: f) == 0)
    }
}
