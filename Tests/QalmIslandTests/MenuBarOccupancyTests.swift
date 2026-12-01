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

    @Test func freeRoomIsTheSpanMinusTheMarginAndUnknownCountsAs44() {
        #expect(IslandPlanner.available(200) == 192)
        #expect(IslandPlanner.available(nil) == 36)
        #expect(IslandPlanner.available(5) == 0)
    }

    @Test func wingsAreSymmetricAndFitTheWiderSide() {
        // The wider side decides both wings: 40 pt of value + 2 × 6 pt padding = 52.
        #expect(IslandPlanner.wing(for: IslandWingContent(left: 18, right: 40, bar: false)) == 52)
        #expect(IslandPlanner.wing(for: IslandWingContent(left: 18, right: 0, bar: false)) == 30)
        #expect(IslandPlanner.wing(for: IslandWingContent(left: 0, right: 0, bar: false)) == IslandConstants.minimumWing)
        #expect(IslandPlanner.wing(for: IslandWingContent(left: 18, right: 400, bar: false)) == IslandConstants.maximumWing)
    }

    @Test func wingsWhenBothSidesHaveRoomElseTheStripUnderTheNotch() {
        let content = IslandWingContent(left: 18, right: 40, bar: true)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 200, rightSpan: 200) == .wings(wing: 52, strip: 6))
        // 52 + the 7 pt ear = 59 must fit the narrower side (span − 8).
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 67, rightSpan: 300) == .wings(wing: 52, strip: 6))
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 66, rightSpan: 300) == .below(ear: 7))
        // Unknown spans (no Accessibility) count as 44: too narrow for these wings.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: nil, rightSpan: nil) == .below(ear: 7))
        // A menu title right at the notch: the ears shrink so the shape stays clear of it.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 12, rightSpan: 300) == .below(ear: 4))
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 0, rightSpan: 300) == .below(ear: 0))
        let noBar = IslandWingContent(left: 18, right: 10, bar: false)
        #expect(IslandPlanner.collapsedMode(noBar, leftSpan: 100, rightSpan: 100) == .wings(wing: 30, strip: 0))
    }

    /// Peek sizes stay within the compact design: about 240–290 wide for common readouts, close
    /// to the notch's height.
    @MainActor @Test func peekIsCompact() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let volume = IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text("62%"), level: 0.62, title: "V"))
        let mode = IslandPlanner.collapsedMode(volume, leftSpan: 300, rightSpan: 300)
        let rect = geometry.rect(for: mode)
        #expect(rect.width >= 230 && rect.width <= 290, "\(rect.width)")
        #expect(rect.height <= 38)
        #expect(IslandConstants.wingFontSize >= IslandConstants.minimumFontSize)
        var battery = IslandBatteryState()
        battery.percent = 82
        battery.charging = true
        battery.onAC = true
        battery.timeRemaining = 3 * 3600 + 41 * 60
        let charging = IslandText.wingContent(.battery(battery, title: "Charging"))
        let chargingRect = geometry.rect(for: IslandPlanner.collapsedMode(charging, leftSpan: 300, rightSpan: 300))
        #expect(chargingRect.width <= 290, "\(chargingRect.width)")
        #expect(chargingRect.height <= 38)
        let open = geometry.rect(for: .expanded(height: 150))
        #expect(open.width >= 400 && open.width <= 440)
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
