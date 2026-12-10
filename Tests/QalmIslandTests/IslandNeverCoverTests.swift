import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Idle faces, urgent items, full screen and an auto-hidden bar take wings only where the free
/// menu bar space is certain. A live activity on a shown bar takes equal wings (round 4) that the
/// menus, status items and indicators shrink; menus that could not be read count as reaching the
/// notch, so nothing grows over them.
@MainActor @Suite struct IslandNeverCoverTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }
    let notch = CGRect(x: 646, y: 924, width: 179, height: 32)

    var shape: CGRect { surface.display.geometry.rect(for: surface.display.mode) }

    static let music = Activity(id: IslandMediaSource.activityID(bundleID: "com.spotify.client"), kind: .nowPlaying,
                                lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                                title: "Spotify")

    func plug(_ on: Bool) {
        h.hub.publish([MetricReading(id: "battery.percent", value: .number(64)),
                       MetricReading(id: "power.source", value: .text(on ? "AC" : "Battery")),
                       MetricReading(id: "battery.isCharging", value: .flag(on))])
    }

    // MARK: (a) no Accessibility: nothing grows over the menus it cannot see

    @Test func noAccessibilityKeepsLiveActivitiesToTheNotch() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)           // room on the right: only the menus are unknown
        let controller = h.makeController()
        controller.start()
        #expect(surface.display.mode == .closed, "idle")
        h.activities.post(islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")))
        #expect(surface.display.mode == .closed, "keep awake: \(surface.display.mode)")
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "music: \(surface.display.mode)")
        plug(true)
        #expect(!shape.insetBy(dx: 0.5, dy: 0).intersects(CGRect(x: 0, y: notch.minY, width: notch.minX, height: notch.height)),
                "plug transient: \(surface.display.mode)")
        h.scheduler.advance(by: IslandConstants.plugSeconds + 0.1)
        #expect(surface.display.mode == .closed, "charging: \(surface.display.mode)")
        controller.stop()
    }

    /// The one width rule: an unknown left does not take the wings to 0; they are equal, at the
    /// default width, clamped only by the measured right.
    @Test func anUnknownLeftIsTheDefaultClampedOnlyByTheKnownRight() {
        let contents = [IslandWingContent(left: 18, right: 40, bar: false),
                        IslandWingContent(left: 18, right: 0, bar: false, smallLeft: 10),
                        IslandWingContent(left: 14, right: 30, compactRight: 24, bar: true, smallLeft: 10)]
        for content in contents {
            for right: CGFloat? in [nil, 0, 20, 30, 43, 300] {
                for idle in [false, true] {
                    for allowsBelow in [false, true] {
                        let mode = IslandPlanner.collapsedMode(content, leftSpan: nil, rightSpan: right, idle: idle,
                                                               allowsBelow: allowsBelow)
                        switch mode {
                        case .wings(let wings):
                            #expect(wings.left == wings.right && wings.left > 0)
                            if let right { #expect(wings.side + wings.ear <= IslandPlanner.available(right)) }
                        case .below(let ear): #expect(ear <= IslandConstants.peekTopRadius)
                        default: #expect(right != nil || (idle && content.right == 0), "unknown sides take the default wings")
                        }
                    }
                }
            }
        }
    }

    // MARK: (b) the right side: status items never close a live activity (round 4)

    @Test func noStatusItemReadStillGivesTheDefaultWings() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)   // plenty of room on the left
        h.system.windows = []
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(liveWingWidth(surface.display.mode).map(IslandPlanner.liveWingRange.contains) == true, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func aStatusItemStraddlingTheNotchEdgeIsNeverCovered() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.windows = []
        h.system.addStatusItem(x: 825 - 6, width: 200)        // the readout, partly behind the notch
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")   // PR 1b: never covered
        controller.stop()
    }

    @Test func theReadoutWideningIntoTheWingsClosesThemUntilItGoes() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        h.system.addStatusItem(x: 825 + 8, width: 179)        // qalm's readout grows into the free span
        h.system.send(.statusItemsChanged)
        h.scheduler.advance(by: IslandConstants.statusItemsSettle)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")   // PR 1b: never covered
        h.system.windows.removeLast()
        h.system.send(.statusItemsChanged)
        h.scheduler.advance(by: IslandConstants.statusItemsSettle)
        #expect(liveWingWidth(surface.display.mode).map(IslandPlanner.liveWingRange.contains) == true, "\(surface.display.mode)")
        controller.stop()
    }

    // MARK: (c) the right span from CoreGraphics window entries

    /// Window entries as `CGWindowListCopyWindowInfo` reported them on a MacBook Air M4 (1470 x 956
    /// points, notch 646 to 825): the Island's own layer-26 window over the notch, qalm's readout
    /// and the Control Center items at layer 25, the menu bar at 24; top-left origin.
    @Test func theRightSpanComesFromCGEntriesOnANotchedDisplay() {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let cg: [(Int, CGFloat, CGFloat)] = [(26, 646, 179), (25, 859, 179), (25, 1038, 38), (25, 1076, 33),
                                             (25, 1326, 146), (24, 0, 1470)]
        let windows = cg.enumerated().map { index, entry in
            IslandWindowInfo(number: index, layer: entry.0, bounds: CGRect(x: entry.1, y: 0, width: entry.2, height: 33),
                             ownerPID: 1, ownerName: nil)
        }
        let items = MenuBarOccupancy.statusItemRects(windows, primaryHeight: 956)
        #expect(items.allSatisfy { $0.minY == 923 && $0.maxY == 956 })   // flipped into the band
        let gotNotch = geometry.notch ?? .null
        #expect(MenuBarOccupancy.rightSpan(notch: gotNotch, band: geometry.band, statusItems: items) == 34)
        // An item at the bottom of the screen in CG terms (y near 956) is not in the menu bar band.
        let low = MenuBarOccupancy.statusItemRects(
            [IslandWindowInfo(number: 9, layer: 25, bounds: CGRect(x: 840, y: 923, width: 30, height: 33), ownerPID: 1)],
            primaryHeight: 956)
        #expect(MenuBarOccupancy.rightSpan(notch: gotNotch, band: geometry.band, statusItems: low) == nil)
        // An item straddling the notch's right edge leaves no room; one wholly behind the notch is ignored.
        #expect(MenuBarOccupancy.rightSpan(notch: gotNotch, band: geometry.band,
                                           statusItems: [CGRect(x: 800, y: 923, width: 60, height: 33)]) == 0)
        #expect(MenuBarOccupancy.rightSpan(notch: gotNotch, band: geometry.band,
                                           statusItems: [CGRect(x: 700, y: 923, width: 60, height: 33)]) == nil)
    }

    // MARK: The fixture from a screenshot: 1000 pt wide, menus up to the notch, status items right

    /// A MacBook Air M4 at 2000 px (1000 pt): the frontmost app's menus end 9 pt left of the notch,
    /// the first status item 14 pt right of it, the clock at the right edge. Round 4 shrank live
    /// wings to the minimum over that item; PR 1b: status items are never covered, so under 36 pt
    /// the Island stays the notch (content on click) and the open shape keeps to a neck in the band.
    @Test func aCrowdedMenuBarLeavesTheNotchAndTheCardKeepsToANeck() throws {
        let screen = notchedScreen(width: 1000, height: 650, notchMinX: 439, notchWidth: 122, safeTop: 22, band: 24)
        h.system.screens = [screen]
        h.system.primaryScreenHeight = 650
        h.system.menuEdge = IslandMenuTitles(maxX: 430, cgY: 0)
        h.system.windows = []
        for (x, width) in [(575.0, 40.0), (615, 34), (649, 30), (679, 120), (799, 32), (831, 38), (869, 61), (930, 70)] {
            h.system.windows.append(IslandWindowInfo(number: Int(x), layer: 25, bounds: CGRect(x: x, y: 0, width: width, height: 24),
                                                     ownerPID: 400, ownerName: "Control Center"))
        }
        let controller = h.makeController()
        controller.start()
        let geometry = surface.display.geometry
        let notch = try #require(geometry.notch)
        let band = geometry.band
        func check(_ label: String) {
            for rect in geometry.visibleRects(for: surface.display.mode) {
                let part = rect.intersection(band)
                guard !part.isNull, part.height > 0.5 else { continue }
                let reach = IslandPlanner.liveWingMinimum + IslandConstants.peekTopRadius
                #expect(part.minX >= notch.minX - reach - 0.5, "\(label): \(part)")
                #expect(part.maxX <= notch.maxX + reach + 0.5, "\(label): \(part)")
            }
        }
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        check("music")
        plug(true)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        check("plug")
        surface.openCard()
        #expect(surface.display.mode.isExpanded)
        // The card a person opens is never cramped (at least the default width): it may reach
        // over the menus while open, symmetric and flush with the top.
        expectSymmetric(surface.display.mode, geometry, "card")
        controller.stop()
    }

    // MARK: Release audit: urgent items, lock, Accessibility grant

    @Test func anAutopilotPlanIsNotUrgent() {
        let plan = islandActivity("autopilot.plan.1", .autopilot, .ongoing)
        #expect(IslandRanking.rank(of: plan).islandClass != .urgent)
    }

    @Test func aNoticeWaitingBehindAnUrgentItemShowsWhenItClears() {
        var arbiter = IslandArbiter()
        let needsYou = islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent)
        let notice = islandActivity("notice.saved", .notice, .transient(seconds: 8))
        arbiter.post(needsYou, now: at(0))
        arbiter.post(notice, now: at(1))
        arbiter.advance(now: at(20))
        arbiter.end(id: "autopilot.needsYou", now: at(20))
        #expect(arbiter.presentation().primary?.id == "notice.saved")
    }

    @Test func anUrgentItemOpensInFullScreen() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent))
        h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game"))
        h.system.send(.spaceChanged)
        surface.events.clicked()
        #expect(surface.display.mode.isExpanded)
        controller.stop()
    }

    @Test func aNoticeStillLiveAtUnlockShowsWithWorkingActions() throws {
        let controller = h.makeController()
        controller.start()
        h.power.isScreenAsleepOrLocked = true
        let answered = AnswerCount()
        h.activities.post(Activity(id: "notice.saved", kind: .notice, lifetime: .transient(seconds: 60),
                                   glyph: ActivityGlyph(symbol: "checkmark"), title: "Saved",
                                   actions: [ActivityAction(id: "d", title: "Dismiss", symbol: "") { answered.value += 1 }]))
        h.scheduler.advance(by: 30)
        h.power.isScreenAsleepOrLocked = false
        #expect(controller.content.presentation.primary?.id == "notice.saved")
        let dismiss = try #require(controller.content.actions.first)
        dismiss.run()
        #expect(answered.value == 1)
        controller.stop()
    }

    /// A notice does not outlive its lifetime: one the bus expired during the lock is not replayed
    /// (its actions would do nothing).
    @Test func aNoticeThatExpiredDuringTheLockIsNotReplayed() {
        let controller = h.makeController()
        controller.start()
        h.power.isScreenAsleepOrLocked = true
        h.activities.post(islandActivity("notice.saved", .notice, .transient(seconds: 8)))
        h.scheduler.advance(by: 30)
        #expect(h.activities.current.isEmpty)
        h.power.isScreenAsleepOrLocked = false
        #expect(controller.content.presentation.primary?.id != "notice.saved")
        #expect(controller.content.presentation.queued.isEmpty)
        controller.stop()
    }

    // MARK: A hidden menu bar: nothing visible to cover

    static let timer = islandActivity("timer.tea", .timer, .ongoing, readout: .text("4:59"))
    static let fullScreenGame = IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game")

    @Test func fullScreenKeepsTheSpanMeasuredWhileTheBarShowed() {
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.timer)
        #expect(shape.maxX > notch.maxX + 0.5, "shown: \(surface.display.mode)")
        h.system.windows = [Self.fullScreenGame]                  // no menu bar, no status items
        h.system.send(.spaceChanged)
        h.activities.post(islandActivity("timer.tea", .timer, .ongoing, readout: .text("4:58")))
        #expect(surface.last?.visible == true)
        #expect(shape.maxX > notch.maxX + 0.5, "full screen: \(surface.display.mode)")
        #expect(shape.maxX <= 825 + 120 - IslandConstants.occupancyMargin + 0.5)
        controller.stop()
    }

    @Test func aNeverMeasuredSideGetsNoWingInFullScreenAndAutoHide() {
        // Full screen from the start: nothing was ever measured, so no room on either side.
        h.system.windows = [Self.fullScreenGame]
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.timer)
        _ = (shape, notch)
        expectSymmetric(surface.display.mode, surface.display.geometry, "full screen")   // the default, both sides
        controller.stop()
    }

    @Test func anAutoHiddenBarNeverMeasuredGetsNoWing() {
        h.system.menuBarAutoHides = true
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        _ = (shape, notch)
        expectSymmetric(surface.display.mode, surface.display.geometry, "auto-hidden")
        controller.stop()
    }

    @Test func anAutoHiddenBarKeepsTheRightSpanMeasuredWhileItShowed() {
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(shape.maxX > notch.maxX + 0.5, "shown: \(surface.display.mode)")
        h.system.menuBarAutoHides = true
        h.system.windows = [IslandWindowInfo(number: 40, layer: 0, bounds: CGRect(x: 100, y: 80, width: 900, height: 600),
                                             ownerPID: 77, ownerName: "Notes")]
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == true)
        #expect(shape.maxX > notch.maxX + 0.5, "auto-hidden: \(surface.display.mode)")
        #expect(abs((notch.minX - shape.minX) - (shape.maxX - notch.maxX)) <= 1, "symmetric: \(surface.display.mode)")
        controller.stop()
    }

    // MARK: Status item moves and resizes are coalesced

    @Test func aBurstOfStatusItemChangesIsOneReMeasure() {
        let controller = h.makeController()
        controller.start()
        let before = h.system.windowReads
        for _ in 0..<20 {
            h.system.send(.statusItemsChanged)
            h.scheduler.advance(by: 0.01)
        }
        #expect(h.system.windowReads == before)
        h.scheduler.advance(by: IslandConstants.statusItemsSettle)
        #expect(h.system.windowReads == before + 1)
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    @Test func anUrgentItemHoldingTheQueueKeepsThePostOrder() {
        var arbiter = IslandArbiter()
        arbiter.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing, urgency: .urgent), now: at(0))
        arbiter.post(islandActivity("notice.first", .notice, .transient(seconds: 8)), now: at(1))
        arbiter.post(islandActivity("notice.second", .notice, .transient(seconds: 8)), now: at(2))
        for second in 3...20 { arbiter.advance(now: at(Double(second))) }
        arbiter.end(id: "autopilot.needsYou", now: at(21))
        // Recency within a rank (rule 2): the later notice first, the earlier one still waiting.
        #expect(arbiter.presentation().primary?.id == "notice.second")
        #expect(arbiter.presentation().queued.map(\.id) == ["notice.first"])
    }

    @Test func theMenusRowAsksThroughThePermissionCenterAndFollowsTheGrant() {
        let model = IslandSettingsModel(context: h.context, isTrusted: { false })
        #expect(model.accessibilityTrusted == false)
        model.allowAccessibility()
        #expect(h.base.permissions.requests == [.accessibility])
        h.base.permissions.send(.accessibility, .granted)
        #expect(model.accessibilityTrusted)
    }
}

@MainActor final class AnswerCount { var value = 0 }

/// The never-cover rules with the bar along the bezel on: an event's bar never reaches a measured
/// menu title or status item (the one width rule clamps both sides to the tighter one), and where
/// that leaves under 80 pt a side, events keep the wings.
@MainActor @Suite struct IslandNeverCoverAutoBezelTests {
    @Test func theAutoBarNeverCoversAMeasuredMenuOrStatusItem() {
        let margin = IslandConstants.occupancyMargin
        for (menuEnd, statusX) in [(CGFloat(300), CGFloat(1100)), (500, 1000), (560, 900), (600, 870), (640, 830), (300, 845)] {
            let h = IslandHarness(autoBezel: true)
            h.settings.set(.islandExpandOn, .click)
            h.system.menuEdge = IslandMenuTitles(maxX: menuEnd, cgY: 0)
            h.system.addStatusItem(x: statusX)
            let controller = h.makeController()
            controller.start()
            for activity in [IslandNeverCoverTests.music,
                             Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 10),
                                      glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("96 W"), title: "Charger"),
                             islandActivity("timer.finished.a", .timer, .transient(seconds: 10), urgency: .urgent)] {
                h.activities.post(activity)
                let surface = h.surfaces.live[0]
                let mode = surface.display.mode
                let geometry = surface.display.geometry
                expectSymmetric(mode, geometry, "menus \(menuEnd) status \(statusX) \(activity.id)")
                if case .bezel(let bar) = mode {
                    let rect = geometry.rect(for: mode)
                    #expect(bar.side >= IslandConstants.bezelAutoMinimumSide)
                    #expect(rect.minX >= menuEnd + margin - 0.5, "menus \(menuEnd): \(rect)")
                    #expect(rect.maxX <= statusX - margin + 0.5, "status \(statusX): \(rect)")
                }
            }
            controller.stop()
        }
    }
}
