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

    @Test func menuSpansFromEveryTitleOnEachSideOfTheNotch() {
        func title(_ minX: CGFloat, _ maxX: CGFloat) -> CGRect { CGRect(x: minX, y: 0, width: maxX - minX, height: 24) }
        // Menus ending at 400: the whole of 400...notch is free; nothing past the notch.
        let short = MenuBarOccupancy.menuSpans(notch: notch, titles: [title(10, 40), title(50, 120), title(360, 400)])
        #expect(short.left == 246 && short.right == nil)
        // Menus that macOS moved past the notch: the left reaches it, the right starts 10 pt after it.
        let overflow = MenuBarOccupancy.menuSpans(notch: notch, titles: [title(10, 40), title(600, 640),
                                                                           title(notch.maxX + 10, notch.maxX + 60)])
        #expect(overflow.left == 6 && overflow.right == 10)
        // A title straddling the notch's left edge leaves no room.
        #expect(MenuBarOccupancy.menuSpans(notch: notch, titles: [title(600, 700)]).left == 0)
        // Not read: the menus count as reaching the notch.
        let unread = MenuBarOccupancy.menuSpans(notch: notch, titles: nil)
        #expect(unread.left == 0 && unread.right == nil)
    }

    @Test func freeRoomIsTheSpanMinusTheMarginAndUnknownIsNone() {
        #expect(IslandConstants.occupancyMargin == 12)
        #expect(IslandPlanner.available(200) == 188)
        #expect(IslandPlanner.available(nil) == 0)
        #expect(IslandPlanner.available(5) == 0)
    }

    @Test func aWingIsItsContentPlusPaddingWithinTheLimits() {
        #expect(IslandPlanner.wing(40) == 52)                       // 40 pt + 2 × 6 pt padding
        #expect(IslandPlanner.wing(18) == 30)
        #expect(IslandPlanner.wing(0) == IslandConstants.minimumWing)
        #expect(IslandPlanner.wing(400) == 412)                     // never capped here...
        // ...instead a wing wider than the maximum is never chosen, so text is never clipped.
        let tooWide = IslandWingContent(left: 16, right: 150, bar: false)
        #expect(IslandPlanner.collapsedMode(tooWide, leftSpan: 400, rightSpan: 400)
                == .wings(IslandWings(left: 28, right: 28, strip: 0, layout: .symbol(onLeft: true))))
    }

    @Test func equalWingsWhileBothSidesHaveRoomThenUnequalThenTheStripUnderTheNotch() {
        let content = IslandWingContent(left: 18, right: 40, bar: true)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 200, rightSpan: 200) == .wings(wing: 52, strip: 6))
        // 52 + the 7 pt ear = 59 fits the narrower side (span − 12): still equal.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 71, rightSpan: 300) == .wings(wing: 52, strip: 6))
        // One point less on the left: no uneven pair; the symbol alone, in an equal pair.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 70, rightSpan: 300)
                == .wings(IslandWings(left: 30, right: 30, strip: 6, layout: .symbol(onLeft: true))))
        // A menu title right at the notch: no lopsided single wing for a live activity; a level
        // readout (allowed below) takes the strip, anything else stays closed.
        let oneSided = IslandMode.below(ear: 0)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 12, rightSpan: 300) == oneSided)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 0, rightSpan: 300) == oneSided)
        // Only both sides tight: the strip, ears shrunk to fit.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 12, rightSpan: 12) == .below(ear: 0))
        let noBar = IslandWingContent(left: 18, right: 10, bar: false)
        #expect(IslandPlanner.collapsedMode(noBar, leftSpan: 100, rightSpan: 100) == .wings(wing: 30, strip: 0))
    }

    /// Round 2 H, the user's screenshot: keep awake on, the app's menus end far left of the notch
    /// ("Help", left span about 500), the first status item 120 pt right of it. Both cases fail on
    /// the old code: the face read "AWAKE" in capitals; and with the left span unread (no
    /// Accessibility, as after a reinstall resets the grant) the old planner counted it as 44 pt,
    /// required both equal wings to hold the text (64 pt > 36) and hung a black tab under the
    /// notch. With both spans read, the old planner's equal 57 pt wings did fit (64 ≤ 112), so the
    /// tab on the user's Mac points to the unread left span.
    @MainActor @Test func keepAwakeFitsInWingsBesideTheNotchOnTheUsersScreen() throws {
        let content = IslandContentModel()
        content.presentation = IslandPresentation(
            primary: IslandEntry(activity: Activity(id: "control.keepAwake", kind: .keepAwake, lifetime: .ongoing,
                                                    glyph: ActivityGlyph(symbol: "cup.and.saucer", tint: .accent),
                                                    readout: .text("AWAKE"), title: "Keeping awake"),
                                 rank: IslandRanking.rank(of: Activity(id: "control.keepAwake", kind: .keepAwake,
                                                                       lifetime: .ongoing, glyph: ActivityGlyph(symbol: "c"),
                                                                       readout: .none, title: "")), count: 1),
            badges: [], queued: [], trayRows: [])
        let face = try #require(content.collapsedFace)
        #expect(face.value == .text("Awake"))                      // sentence case, not capitals
        let wanted = IslandText.wingContent(face)
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        // Unread menus (nil): no lopsided wing; the readout is in the expanded Island.
        if case .wings(let one) = IslandPlanner.collapsedMode(wanted, leftSpan: nil, rightSpan: 120, allowsBelow: false) {
            #expect(one.left == one.right)                         // unread menus: the default, clamped by the right
        } else { Issue.record("expected symmetric wings") }
        for leftSpan: CGFloat? in [500] {
            let mode = IslandPlanner.collapsedMode(wanted, leftSpan: leftSpan, rightSpan: 120)
            guard case .wings(let wings) = mode else {
                Issue.record("left \(String(describing: leftSpan)): expected wings, got \(mode)")
                continue
            }
            #expect(!wings.compact)                                 // room for the full-size text
            let rect = geometry.rect(for: mode)
            #expect(rect.height == notch.height)                    // along the bezel, nothing hangs below
            #expect(rect.maxX - notch.maxX <= 108)                  // clear of the status items (120 − 12)
        }
    }

    @Test func textShrinksBeforeTheLayoutFallsBack() {
        // 70 pt of value at 13 pt, 58 at 11 pt. Right room 80: 70 + 12 + 7 = 89 does not fit, 58 + 12 + 7 does.
        let content = IslandWingContent(left: 16, right: 70, compactRight: 58, bar: false)
        let mode = IslandPlanner.collapsedMode(content, leftSpan: 300, rightSpan: 92)
        // Still equal wings (70 each), only the text is smaller.
        #expect(mode == .wings(IslandWings(left: 70, right: 70, strip: 0, layout: .split, compact: true)))
        if case .wings(let wings) = mode { #expect(wings.fontSize == IslandConstants.minimumFontSize) }
    }

    @Test func oneSidedWingsWhenOnlyOneSideHasRoom() {
        let content = IslandWingContent(left: 16, right: 30, bar: false)
        // Room on one side only: never a lopsided single wing for a live activity: closed (or the
        // strip, where allowed), the content is in the expanded Island.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 18, rightSpan: 300, allowsBelow: false) == .closed)
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 300, rightSpan: 18, allowsBelow: false) == .closed)
    }

    /// V2, the render "L10 / R200": a side under 15 pt used to need a full ear and the 8 pt margin
    /// even with no wing there, so a live activity fell back to the black tab under the notch. Now
    /// a side without a wing only takes the ear it has room for; the tab is for both sides tight.
    @Test func oneTightSideNeverSendsALiveActivityUnderTheNotch() {
        let content = IslandWingContent(left: 18, right: 36, bar: false)
        for tight: CGFloat in [0, 8, 10, 12, 13, 14] {
            // A live activity with one tight side: closed where the strip is not allowed (no lopsided wing).
            #expect(IslandPlanner.collapsedMode(content, leftSpan: tight, rightSpan: 200, allowsBelow: false) == .closed)
            #expect(IslandPlanner.collapsedMode(content, leftSpan: 200, rightSpan: tight, allowsBelow: false) == .closed)
            // An idle face may use one side too, never the tab.
            if case .below = IslandPlanner.collapsedMode(content, leftSpan: tight, rightSpan: 200, idle: true) {
                Issue.record("idle face under the notch")
            }
        }
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 10, rightSpan: 10) == .below(ear: 0))
    }

    @Test func theSymbolAloneBeforeTheStripAndNeverTheStripForAnIdleFace() {
        let content = IslandWingContent(left: 16, right: 60, bar: false)
        // Room for a 28 pt symbol wing (+7) on the left, not for the value anywhere.
        let live = IslandPlanner.collapsedMode(content, leftSpan: 48, rightSpan: 48)
        #expect(live == .wings(IslandWings(left: 28, right: 28, strip: 0, layout: .symbol(onLeft: true))))
        // An idle face (menu bar readout, pinned metric) is useless as a bare symbol: closed.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 48, rightSpan: 48, idle: true) == .closed)
        // Not even the symbol fits: the strip for a live activity, closed for an idle face.
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 30, rightSpan: 30) == .below(ear: 7))
        #expect(IslandPlanner.collapsedMode(content, leftSpan: 30, rightSpan: 30, idle: true) == .closed)
        // Plenty of room: an idle face gets wings like anything else.
        if case .wings = IslandPlanner.collapsedMode(content, leftSpan: 300, rightSpan: 300, idle: true) {} else {
            Issue.record("idle face with room should get wings")
        }
    }

    @MainActor @Test func aLongReadoutKeepsItsFirstFieldsInTheWings() {
        #expect(IslandText.wingText("21.6W 41°C 82%") == "21.6W")
        #expect(IslandText.wingText("41° 82%") == "41° 82%")
        #expect(IslandText.wingText("21.6W\u{2007}41°C") == "21.6W")      // figure-space padding is not a field
        #expect(IslandText.wingText("AirPods Pro") == "AirPods")
        #expect(IslandText.wingText("Bluetoothheadset") == "Bluetoo…")
        #expect(IslandText.wingText("AWAKE") == "Awake")
        #expect(IslandText.wingText("67 W") == "67 W")                  // units keep their case
        #expect(IslandText.wingText("62%") == "62%")
    }

    /// The lead's ruling: an auto-hidden bar on a normal desktop is not full screen.
    @Test func anAutoHiddenBarOnTheDesktopIsNotFullScreen() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let window = IslandWindowInfo(number: 20, layer: 0, bounds: CGRect(x: 100, y: 80, width: 900, height: 600),
                                      ownerPID: 77, ownerName: "Notes")
        let filling = IslandWindowInfo(number: 21, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                       ownerPID: 77, ownerName: "Keynote")
        #expect(MenuBarPresence.state(windows: [window], displayCG: display, frontmostPID: 77, autoHides: true) == .autoHidden)
        // The setting off: a hidden bar can only be full screen.
        #expect(MenuBarPresence.state(windows: [window], displayCG: display, frontmostPID: 77, autoHides: false) == .fullScreen)
        // Auto-hide on, but the frontmost app fills the display (under the notch band): full screen.
        #expect(MenuBarPresence.state(windows: [filling], displayCG: display, frontmostPID: 77, autoHides: true) == .fullScreen)
        // S2: with auto-hide on, the bar's momentary reveal (the pointer at the top) is not a
        // change: still auto-hidden, so idle faces do not flash in and out.
        #expect(MenuBarPresence.state(windows: [statusItem(x: 1001), window], displayCG: display, frontmostPID: 77,
                                      autoHides: true) == .autoHidden)
        #expect(MenuBarPresence.state(windows: [statusItem(x: 1001), window], displayCG: display, frontmostPID: 77,
                                      autoHides: false) == .shown)
    }

    /// N1: a zoomed window fills the display like a full-screen one. Accessibility tells them
    /// apart; without it, the desktop (the Dock's wallpaper window) is on screen only beside a
    /// zoomed window, not in a full-screen Space.
    @Test func aZoomedWindowIsNotAFullScreenSpace() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let filling = IslandWindowInfo(number: 21, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                       ownerPID: 77, ownerName: "Safari")
        let wallpaper = IslandWindowInfo(number: 2, layer: -2_147_483_624, bounds: display, ownerPID: 90, ownerName: "Dock")
        func state(_ windows: [IslandWindowInfo], ax: Bool?) -> MenuBarState {
            MenuBarPresence.state(windows: windows, displayCG: display, frontmostPID: 77, autoHides: true,
                                  focusedWindowFullScreen: ax)
        }
        #expect(state([filling], ax: true) == .fullScreen)
        #expect(state([filling, wallpaper], ax: false) == .autoHidden)      // zoomed, Accessibility says so
        #expect(state([filling, wallpaper], ax: nil) == .autoHidden)        // zoomed: the desktop is there
        #expect(state([filling], ax: nil) == .fullScreen)                   // a full-screen Space: no desktop
        // A wallpaper window of another display does not count for this one.
        let other = IslandWindowInfo(number: 3, layer: -2_147_483_624, bounds: CGRect(x: 1470, y: 0, width: 1920, height: 1080),
                                     ownerPID: 90, ownerName: "Dock")
        #expect(state([filling, other], ax: nil) == .fullScreen)
    }

    /// N2: with "Displays have separate Spaces" off only the primary display has a menu bar; a
    /// secondary display never shows one, which is not full screen.
    @Test func aDisplayWithoutAMenuBarIsShown() {
        let external = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        let window = IslandWindowInfo(number: 20, layer: 0, bounds: CGRect(x: 1600, y: 100, width: 900, height: 600),
                                      ownerPID: 77, ownerName: "Notes")
        #expect(MenuBarPresence.state(windows: [window], displayCG: external, frontmostPID: 77, autoHides: false)
                == .fullScreen)                                             // the old reading
        #expect(MenuBarPresence.state(windows: [window], displayCG: external, frontmostPID: 77, autoHides: false,
                                      hasMenuBar: false) == .shown)
        #expect(MenuBarPresence.state(windows: [window], displayCG: external, frontmostPID: 77, autoHides: true,
                                      hasMenuBar: false) == .shown)
        // A game covering it is still full screen.
        let game = IslandWindowInfo(number: 10, layer: 0, bounds: external, ownerPID: 77, ownerName: "Game")
        #expect(MenuBarPresence.state(windows: [game], displayCG: external, frontmostPID: 77, autoHides: false,
                                      hasMenuBar: false) == .fullScreen)
    }

    @Test func theMenuBarHiddenSignalIsSharedAndNeverGuesses() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let bar = IslandWindowInfo(number: 3, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33),
                                   ownerPID: 1, ownerName: "Window Server")
        let app = IslandWindowInfo(number: 20, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                   ownerPID: 77, ownerName: "Keynote")
        // Nothing read: never claimed hidden.
        #expect(!MenuBarPresence.isHidden(windows: [], displayCG: display, frontmostPID: 77))
        // The bar (or any status item) along the top edge: shown, even with a zoomed window.
        #expect(!MenuBarPresence.isHidden(windows: [bar, app], displayCG: display, frontmostPID: 77))
        #expect(!MenuBarPresence.isHidden(windows: [statusItem(x: 1001), app], displayCG: display, frontmostPID: 77))
        // A full-screen Space: windows, but no bar and no status item on this display.
        #expect(MenuBarPresence.isHidden(windows: [app], displayCG: display, frontmostPID: 77))
        // A bar on another display does not count for this one.
        let external = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        #expect(MenuBarPresence.isHidden(windows: [bar, app], displayCG: external, frontmostPID: 77))
        // A game covering the whole display, bar or not.
        let game = IslandWindowInfo(number: 10, layer: 0, bounds: display, ownerPID: 77, ownerName: "Game")
        #expect(MenuBarPresence.isHidden(windows: [bar, game], displayCG: display, frontmostPID: 77))
    }

    /// Peek sizes stay within the compact design: about 240–290 wide for common readouts, close
    /// to the notch's height.
    @MainActor @Test func peekIsCompact() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let volume = IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text("62%"), level: 0.62, title: "V"))
        let mode = IslandPlanner.collapsedMode(volume, leftSpan: 300, rightSpan: 300)
        let rect = geometry.rect(for: mode)
        // 13 pt medium text (E#14) makes "100%" a few points wider than at 12 pt.
        #expect(rect.width >= 230 && rect.width <= 300, "\(rect.width)")
        #expect(rect.height <= 38)
        #expect(IslandConstants.wingFontSize >= IslandConstants.minimumFontSize)
        var battery = IslandBatteryState()
        battery.percent = 82
        battery.charging = true
        battery.onAC = true
        battery.timeRemaining = 3 * 3600 + 41 * 60
        // The closed Island's battery face: one short value, no second line (`compact`).
        let charging = IslandText.wingContent(.battery(battery, title: "Charging", compact: true))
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
