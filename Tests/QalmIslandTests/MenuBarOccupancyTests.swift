import CoreGraphics
import QalmCore
import Testing
@testable import QalmIsland

/// Spec 6.2 "Wing width and menu bar occupancy" and 6.3 full screen.
@Suite struct MenuBarOccupancyTests {
    let notch = CGRect(x: 646, y: 924, width: 179, height: 32)
    let band = CGRect(x: 0, y: 923, width: 1470, height: 33)

    func statusItem(x: CGFloat, width: CGFloat = 31, number: Int = 1) -> IslandWindowInfo {
        IslandWindowInfo(number: number, layer: 25, bounds: CGRect(x: x, y: 0, width: width, height: 33),
                         ownerPID: 400, ownerName: "Control Center")
    }

    @Test func coordinatesRoundTrip() {
        let cg = CGRect(x: 1001, y: 0, width: 31, height: 33)
        let appKit = MenuBarOccupancy.appKitRect(fromCG: cg, primaryHeight: 956)
        #expect(appKit == CGRect(x: 1001, y: 923, width: 31, height: 33))
        #expect(MenuBarOccupancy.cgRect(fromAppKit: appKit, primaryHeight: 956) == cg)
    }

    @Test func rightSpanIsLeftmostStatusItemMinusNotchRight() {
        let windows = [statusItem(x: 1001), statusItem(x: 1100, number: 2),
                       IslandWindowInfo(number: 3, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33),
                                        ownerPID: 1, ownerName: "Window Server"),
                       // An item hidden behind the notch is not free space's edge.
                       statusItem(x: 700, number: 4),
                       // A huge window number (our own status items) is fine as an Int.
                       IslandWindowInfo(number: 4_294_967_296, layer: 25, bounds: CGRect(x: 960, y: 0, width: 80, height: 33),
                                        ownerPID: 9, ownerName: "qalm")]
        let rects = MenuBarOccupancy.statusItemRects(windows, primaryHeight: 956)
        #expect(rects.count == 4)
        #expect(MenuBarOccupancy.rightSpan(notch: notch, band: band, statusItems: rects) == CGFloat(135))
    }

    @Test func rightSpanIgnoresOtherDisplaysAndIsUnknownWithoutItems() {
        // A status item on an external display above (CG y negative).
        let other = IslandWindowInfo(number: 5, layer: 25, bounds: CGRect(x: 900, y: -1080, width: 30, height: 24),
                                     ownerPID: 400, ownerName: "Control Center")
        let rects = MenuBarOccupancy.statusItemRects([other], primaryHeight: 956)
        #expect(MenuBarOccupancy.rightSpan(notch: notch, band: band, statusItems: rects) == nil)
        #expect(MenuBarOccupancy.rightSpan(notch: notch, band: band, statusItems: []) == nil)
    }

    @Test func leftSpanFromLastMenuTitle() {
        #expect(MenuBarOccupancy.leftSpan(notch: notch, lastMenuTitleMaxX: 400) == 246)
        #expect(MenuBarOccupancy.leftSpan(notch: notch, lastMenuTitleMaxX: 700) == 0)
        #expect(MenuBarOccupancy.leftSpan(notch: notch, lastMenuTitleMaxX: nil) == nil)
    }

    @Test func wingWidthRule() {
        #expect(MenuBarOccupancy.wingWidth(wanted: 40, span: 200) == 40)
        #expect(MenuBarOccupancy.wingWidth(wanted: 120, span: 100) == 92)
        #expect(MenuBarOccupancy.wingWidth(wanted: 120, span: nil) == 36)      // unknown counts as 44
        #expect(MenuBarOccupancy.wingWidth(wanted: 40, span: 31) == nil)        // 23 pt: not drawn
        #expect(MenuBarOccupancy.wingWidth(wanted: 40, span: 32) == 24)
        #expect(MenuBarOccupancy.wingWidth(wanted: 20, span: 200) == nil)
    }

    @Test func idleGlyphIsDroppedWhenItDoesNotFit() {
        let plan = WingPlanner.plan(.idle(leftWanted: 40, rightWanted: 40), leftSpan: 20, rightSpan: 300)
        #expect(plan.left == nil)
        #expect(plan.right == Wing(width: 40, role: .content))
        #expect(!plan.peek)
        let none = WingPlanner.plan(.idle(leftWanted: nil, rightWanted: 40), leftSpan: 300, rightSpan: 300)
        #expect(none.left == nil)
    }

    @Test func transientMovesToPeekWhenAWingHasNoRoom() {
        let fits = WingPlanner.plan(.live(.transient, leftWanted: 40, rightWanted: 100), leftSpan: 300, rightSpan: 300)
        #expect(fits.left?.width == 40 && fits.right?.width == 100 && !fits.peek)
        let tight = WingPlanner.plan(.live(.transient, leftWanted: 40, rightWanted: 100), leftSpan: 10, rightSpan: 300)
        #expect(tight == WingPlan(left: nil, right: nil, peek: true))
        let urgent = WingPlanner.plan(.live(.urgent, leftWanted: 40, rightWanted: 100), leftSpan: 300, rightSpan: 0)
        #expect(urgent.peek)
    }

    @Test func ongoingKeepsABadgeDotOnTheOtherWingOrPeeks() {
        let rightOnly = WingPlanner.plan(.live(.ongoing, leftWanted: 40, rightWanted: 100), leftSpan: 10, rightSpan: 300)
        #expect(rightOnly == WingPlan(left: nil, right: Wing(width: 24, role: .badgeDot), peek: false))
        let leftOnly = WingPlanner.plan(.live(.ongoing, leftWanted: 40, rightWanted: 100), leftSpan: 300, rightSpan: 10)
        #expect(leftOnly == WingPlan(left: Wing(width: 24, role: .badgeDot), right: nil, peek: false))
        let neither = WingPlanner.plan(.live(.ongoing, leftWanted: 40, rightWanted: 100), leftSpan: 10, rightSpan: 10)
        #expect(neither.peek)
    }

    @MainActor @Test func wantedReadoutWidthStaysBetween24And120() {
        #expect(WingPlanner.wantedRightWidth(.text("67 W"), count: 1, badges: 0) == CGFloat(48))
        #expect(WingPlanner.wantedRightWidth(.none, count: 1, badges: 0) == 24)
        #expect(WingPlanner.wantedRightWidth(.level(0.5), count: 1, badges: 2) == 113)
        #expect(WingPlanner.wantedRightWidth(.text("TXT 1.2k"), count: 5, badges: 2) == 120)
    }

    @Test func fullScreenWindowOfTheFrontmostAppHidesTheIsland() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let game = IslandWindowInfo(number: 10, layer: 0, bounds: display, ownerPID: 77, ownerName: "Roblox")
        let normal = IslandWindowInfo(number: 11, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                      ownerPID: 77, ownerName: "Roblox")
        #expect(MenuBarOccupancy.coversDisplay([game], frontmostPID: 77, displayCG: display))
        #expect(!MenuBarOccupancy.coversDisplay([game], frontmostPID: 78, displayCG: display))
        #expect(!MenuBarOccupancy.coversDisplay([normal], frontmostPID: 77, displayCG: display))
        #expect(!MenuBarOccupancy.coversDisplay([game], frontmostPID: nil, displayCG: display))
        let external = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        #expect(!MenuBarOccupancy.coversDisplay([game], frontmostPID: 77, displayCG: external))
    }
}
