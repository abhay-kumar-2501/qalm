import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The running Island with fake windows and system: spec 6.2, 6.3, 6.5 and 6.6 items 9 to 13.
@MainActor @Suite struct IslandControllerTests {
    let h = IslandHarness()

    var surface: FakeSurface { h.surfaces.live[0] }
    var notch: CGRect { CGRect(x: 646, y: 924, width: 179, height: 32) }

    // MARK: Windows

    @Test func startPlacesOnePanelExactlyOnTheNotch() throws {
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live.count == 1)
        let state = try #require(surface.last)
        #expect(state.visible && state.shown)
        #expect(state.mode == .closed)
        #expect(surface.panelFrame == notch)                    // nothing happening: exactly the notch
        let diagnostics = controller.diagnostics
        #expect(diagnostics.windowsOnScreen == 1)
        #expect(diagnostics.listenersInstalled > 0)
        let only = surface
        controller.stop()
        #expect(only.tornDown)
        #expect(h.surfaces.live.isEmpty)
        #expect(controller.diagnostics == .off)
    }

    @Test func idleCostsNoTimedTierAndOnlyAnOpenIslandReadsTheLiveDraw() {
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.load.timedTiers.isEmpty)                  // no idle glyph polls anything
        #expect(h.hub.activeDemand(for: "cpu.load.perCore") == nil)
        #expect(h.scheduler.pending == 0)                       // idle: not a single one-shot
        surface.openCard()                                 // pin it open
        #expect(surface.last?.mode.isExpanded == true)
        #expect(h.hub.activeDemand(for: "battery.percent") == .passive)   // the battery is only listened to
        #expect(h.hub.activeDemand(for: "power.systemLoad") == .live)     // the live draw, while open only
        surface.events.clicked()                                 // close it
        #expect(surface.last?.mode == .closed)
        #expect(h.hub.load.timedTiers.isEmpty)
        controller.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func hoverOpensTheBarFromTheTopOfTheScreenAndTheChevronTheCard() throws {
        let controller = h.makeController()                     // menus far left: the full reach
        controller.start()
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        let bar = try #require(surface.last)
        #expect(bar.mode.isBezel)                               // hover: the bar, never the card
        surface.events.openDetails()
        let state = try #require(surface.last)
        #expect(state.mode.isExpanded)
        let frame = try #require(surface.panelFrame)
        let shape = surface.display.geometry.rect(for: state.mode)
        #expect(shape.maxY == 956)                              // the top edge is the screen's top
        #expect(shape.contains(notch))                          // one shape, containing the notch
        #expect(shape.width == notch.width + 2 * IslandConstants.bezelMaximumSide)   // as wide as the bar it hangs from
        #expect(shape.height >= IslandConstants.expandedMinHeight && shape.height <= IslandConstants.expandedMaxHeight)
        #expect(frame == shape)                                 // no shadow room
        // One width from the top down: no neck, nothing floats under the menu bar.
        #expect(surface.display.geometry.shape(for: state.mode).neck == nil)
        #expect(surface.display.geometry.visibleRects(for: state.mode) == [shape])
        #expect(abs((notch.minX - shape.minX) - (shape.maxX - notch.maxX)) <= 0.5)
        surface.events.exited()
        h.scheduler.advance(by: 3.1)                            // the pinned card's timeout
        #expect(surface.last?.mode == .closed)
        #expect(surface.panelFrame == notch)
        controller.stop()
    }

    @Test func activityMorphsTheShapeAndOneDeadlineClosesIt() throws {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.5), readout: .level(0.5)))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        guard case .wings(let wings) = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        #expect(wings.strip == 0)   // the level bar is under the value in the right wing: no strip
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(notch.minX - rect.minX == rect.maxX - notch.maxX)   // equal wings while both sides have room
        #expect(wings.left >= IslandConstants.minimumWing)
        h.scheduler.advance(by: 1.5)
        #expect(controller.content.presentation.isIdle)
        #expect(surface.display.mode == .closed)
        #expect(h.scheduler.pending == 0)
        controller.stop()
    }

    @Test func aHeldKeyUpdatesTheReadoutInPlaceWithoutResizing() throws {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        func volume(_ level: Double) -> Activity {
            Activity(id: "audio.volume", kind: .audio, lifetime: .transient(seconds: 1.5),
                     glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"), readout: .level(level), title: "Volume",
                     subtitle: IslandFace.percent(level))
        }
        h.activities.post(volume(0.62))
        let first = surface.display.mode
        for level in [0.68, 0.75, 0.81, 0.87, 0.93, 1.0, 0.06] {
            h.scheduler.advance(by: 0.1)
            h.activities.post(volume(level))
            #expect(surface.display.mode == first, "\(level)")   // same shape: no re-animation per tick
        }
        h.scheduler.advance(by: 1.4)
        #expect(controller.content.presentation.primary?.id == "audio.volume")   // 1.5 s after the last change
        h.scheduler.advance(by: 0.1)
        #expect(controller.content.presentation.isIdle)
        controller.stop()
    }

    /// The owner's report: the wings covered the frontmost app's last menus ("Window", "Help").
    /// A menu title right at the notch leaves no room for a wing on that side, so both sides give
    /// way: the notch alone, never under it; menus ending further away bring the wings back.
    @Test func aMenuAtTheNotchLeavesTheNotchAlone() throws {
        h.system.menuEdge = IslandMenuTitles(maxX: 640, cgY: 0)   // a menu title right at the notch
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("power.plug", .power, .transient(seconds: 4), readout: .text("67 W")))
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        _ = notch
        h.system.menuEdge = IslandMenuTitles(maxX: 646 - 69, cgY: 0)   // 69 pt free: 50 pt wings
        h.system.send(.appActivated)
        #expect(liveWingWidth(surface.display.mode) == 50, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func aVisibleSurfaceSilencesItsKindUntilItCloses() {
        h.activities.setSurface("claude.chat", of: .claude, visible: true)   // open before the Island starts
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        h.activities.post(islandActivity("claude.done", .claude, .transient(seconds: 4)))
        #expect(controller.content.presentation.isIdle)
        h.activities.setSurface("claude.chat", of: .claude, visible: false)
        #expect(controller.content.presentation.primary?.id == "claude.streaming")   // the ongoing one returns
        h.activities.setSurface("claude.chat", of: .claude, visible: true)
        #expect(controller.content.presentation.isIdle)
        controller.stop()
    }

    @Test func snapDuringVolumeShowsAfterItThroughTheBus() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        h.scheduler.advance(by: 0.3)
        h.activities.post(islandActivity("windows.snapped", .windowSnap, .transient(seconds: 0.9)))
        h.scheduler.advance(by: 1.0)       // the bus ends the snap at 1.2 s; the arbiter keeps it queued
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        h.scheduler.advance(by: 0.3)       // 1.6 s
        #expect(controller.content.presentation.primary?.id == "windows.snapped")
        h.scheduler.advance(by: 0.9)
        #expect(controller.content.presentation.isIdle)
        controller.stop()
    }

    // MARK: Occupancy

    @Test func wingsFollowTheStatusItemsAndMoveToTheSideWithRoom() throws {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        guard case .wings = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        h.system.windows.removeAll()
        h.system.addStatusItem(x: 850)                   // 25 pt free: 13 pt after the margin
        h.system.send(.appsChanged)
        // Round 2 H: no strip under the notch; symbol and value share the left wing, clear of the item.
        // 13 pt on the right: too tight for the symmetric pair; a timer takes the strip under the notch.
        if case .wings(let wings) = surface.display.mode { #expect(wings.left == wings.right) }
        _ = notch
        // Menus close to the notch too; the item 25 pt right is never covered (PR 1b): the notch alone.
        h.system.menuEdge = IslandMenuTitles(maxX: 620, cgY: 0)
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func leftRoomComesFromTheFrontmostAppsMenuEdge() {
        h.system.menuEdge = IslandMenuTitles(maxX: 620, cgY: 0)   // 26 pt free: 14 after the margin
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        #expect(h.system.menuReads == 1)
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        // 14 pt: under the minimum wing, so the notch alone (never over a menu, never under the notch).
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.send(.appActivated)
        #expect(h.system.menuReads == 2)
        guard case .wings(let wide) = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        #expect(wide.layout == .split)
        controller.stop()
    }

    // MARK: Full screen, lock, displays

    @Test func fullScreenGameShowsOnlyLiveActivitiesAndNeverOpensByItself() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game"))
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == false)                  // an ongoing, non-timer activity: hidden
        #expect(controller.diagnostics.windowsOnScreen == 0)
        // An urgent one is live: it shows on the Island, so no notification is needed.
        h.activities.post(islandActivity("timer.finished.tea", .timer, .transient(seconds: 60), urgency: .urgent))
        #expect(surface.last?.visible == true)
        #expect(controller.isShowing)
        #expect(h.notifier.sent.isEmpty)
        // A notice never opens the Island by itself there.
        h.activities.post(islandActivity("notice.readout.full", .notice, .ongoing))
        #expect(surface.last?.mode.isExpanded == false)
        h.system.windows.removeAll()
        h.system.send(.appActivated)
        #expect(surface.last?.visible == true)
        controller.stop()
    }

    /// Round 2 A4, A5: a native full-screen Space on the notch display never matches the old
    /// "window equals the display" test; the shared signal (no menu bar on screen) does. Idle faces
    /// hide with the menu bar; a timer still shows.
    @Test func fullScreenSpaceHidesIdleFacesButKeepsTimers() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 1150)
        let controller = h.makeController()
        controller.start()
        controller.fallbackText = "21.6W 41°C 82%"
        #expect(surface.last?.visible == true)
        // Keynote playing full screen: the app's window under the notch, no menu bar, no status items.
        h.system.windows = [IslandWindowInfo(number: 30, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                             ownerPID: 77, ownerName: "Keynote")]
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == false)                  // the idle readout hides with the bar
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        #expect(surface.last?.visible == true)                   // a timer is live: it shows
        h.activities.end(id: "timer.running.tea")
        #expect(surface.last?.visible == false)
        h.system.windows = []
        h.system.addStatusItem(x: 1150)
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == true)
        controller.stop()
    }

    @Test func anIdleFaceWithoutRoomStaysClosedAndShowsWhenExpanded() {
        h.system.menuEdge = IslandMenuTitles(maxX: 640, cgY: 0)   // a menu title right at the notch
        h.system.addStatusItem(x: 850)                            // 13 pt of room on the right
        let controller = h.makeController()
        controller.start()
        controller.fallbackText = "21.6W 41°C 82%"
        #expect(surface.display.mode == .closed)                  // never a black tab under the notch
        surface.openCard()
        #expect(surface.last?.mode.isExpanded == true)
        #expect(controller.content.idleReadout == "21.6W 41°C 82%")
        controller.stop()
    }

    @Test func lockOrdersEverythingOutDiscardsTransientsAndRebuildsOnWake() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing))
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        surface.events.clicked()
        #expect(h.scheduler.pending > 0)
        h.power.isScreenAsleepOrLocked = true
        #expect(surface.last?.visible == false)
        #expect(controller.diagnostics.oneShotsPending == 0)
        h.activities.post(islandActivity("clipboard.captured", .clipboard, .transient(seconds: 1.2)))
        h.power.isScreenAsleepOrLocked = false
        #expect(surface.last?.visible == true)
        #expect(controller.content.presentation.primary?.id == "timer.running.tea")
        #expect(controller.content.presentation.queued.isEmpty)
        controller.stop()
    }

    @Test func screenChangesRebuildWithoutStrayWindows() {
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live.count == 1)
        // Lid closed, an external display only: the pill on it.
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        h.system.send(.screensChanged)
        #expect(h.surfaces.live.count == 1)
        #expect(h.surfaces.live[0].display.geometry.usesPill)
        #expect(h.surfaces.made.count == 2)
        // Idle: the pill is hidden, so nothing is on screen.
        #expect(controller.diagnostics.windowsOnScreen == 0)
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        #expect(h.surfaces.live[0].last?.shown == true)
        h.scheduler.advance(by: 1.6)
        #expect(h.surfaces.live[0].last?.shown == false)
        controller.stop()
    }

    @Test func displaySettingAllPutsAnIslandOnEveryDisplay() {
        h.system.screens = [defaultBuiltIn, plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7)]
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live.count == 1)
        h.settings.set(.islandDisplay, .all)
        #expect(h.surfaces.live.count == 2)
        h.settings.set(.islandPillWhenIdle, true)
        #expect(h.surfaces.live.first { $0.display.geometry.usesPill }?.last?.shown == true)
        controller.stop()
    }

    @Test func hideWhileSharingReachesTheWindows() {
        let controller = h.makeController()
        controller.start()
        // Off by default: ScreenCaptureKit on macOS 15+ is reported to ignore `sharingType = .none`,
        // so qalm does not imply a guarantee it cannot keep.
        #expect(surface.last?.hideWhileSharing == false)
        h.settings.set(.islandHideWhileSharing, true)
        #expect(surface.last?.hideWhileSharing == true)
        controller.stop()
    }

    // MARK: Settings and content

    @Test func noticeNeverOpensTheIslandAndSettlesToABadge() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("notice.readout.full", .notice, .ongoing))
        #expect(surface.last?.mode.isExpanded == false)
        h.scheduler.advance(by: 8)
        #expect(surface.last?.mode.isExpanded == false)
        #expect(controller.content.presentation.primary?.id == "notice.readout.full")   // a badge-only primary now
        controller.stop()
    }

    @Test func kindSwitchRemovesItsSourceAndActivities() {
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.activeDemand(for: "audio.output.volume") == .event)
        #expect(h.hub.activeDemand(for: "display.brightnessEvents") == .event)
        h.settings.set(.islandKindEnabled(.audio), false)
        #expect(h.hub.activeDemand(for: "audio.output.volume") == nil)
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        #expect(controller.content.presentation.isIdle)
        h.settings.set(.islandKindEnabled(.brightness), false)
        #expect(h.hub.activeDemand(for: "display.brightnessEvents") == nil)   // the watch stops
        controller.stop()
    }

    @Test func idleIsExactlyTheNotchAndTheFallbackTextShowsInWings() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 1150)
        let controller = h.makeController()
        controller.start()
        #expect(surface.display.mode == .closed)
        controller.fallbackText = "21.6W 41°C 82%"
        if case .wings = surface.display.mode {} else { Issue.record("expected wings, got \(surface.display.mode)") }
        controller.fallbackText = nil
        #expect(surface.display.mode == .closed)
        controller.stop()
    }

    @Test func aPinnedMetricIsShownWhileIdleAtTheAmbientTier() throws {
        h.hub.publish("thermal.soc.max", .number(41.23))
        h.settings.set(.islandRightGlyph, .metric("thermal.soc.max"))   // what Telemetry's "Pin to Island" writes
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.activeDemand(for: "thermal.soc.max") == .ambient)
        let glyph = try #require(controller.content.pinnedMetric)
        #expect(glyph.text.contains("41"))
        #expect(glyph.state == .normal)
        #expect(surface.display.mode != .closed)
        let before = surface.display.mode
        h.hub.publish("thermal.soc.max", .number(99.5))                  // a new value, same padded width
        #expect(controller.content.pinnedMetric?.text.contains("99") == true)
        #expect(surface.display.mode == before)
        h.settings.set(.islandRightGlyph, .metric("no.such.metric"))     // a metric the hub lacks: nothing
        #expect(surface.display.mode == .closed)
        #expect(h.hub.activeDemand(for: "thermal.soc.max") == nil)
        controller.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func quickActionsOfferOnlyRegisteredVerbs() {
        h.verbs.register(Verb(id: "time.startTimer", title: "Timer", feature: .time,
                              parameters: [VerbParameter(name: "duration", title: "Duration", kind: .duration)],
                              effect: .benign, describe: { _ in "" }, run: { _, _ in .done(nil) }))
        let controller = h.makeController()
        controller.start()
        surface.openCard()
        #expect(controller.content.quickActions.map(\.id) == ["time.startTimer", "island.settings"])
        #expect(controller.content.quickActions.first?.title == "5-Minute Timer")   // says what it starts
        #expect(controller.content.actions.count <= IslandConstants.maxActions)
        controller.stop()
    }

    /// B9: keep awake is a toggle that shows its state, and any action closes the Island.
    @Test func keepAwakeIsAToggleAndAnActionClosesTheIsland() throws {
        func verb(_ id: String) -> Verb {
            Verb(id: id, title: id, feature: .control, effect: .benign, describe: { _ in "" }, run: { _, _ in .done(nil) })
        }
        h.verbs.register(verb("control.keepAwake"))
        h.verbs.register(verb("control.keepAwakeOff"))
        let controller = h.makeController()
        controller.start()
        surface.openCard()
        let off = try #require(controller.content.quickActions.first { $0.id == "control.keepAwake" })
        #expect(off.title == "Keep awake" && off.isOn == false && !off.isFilled)   // V5: the fill is the state
        h.activities.post(islandActivity("control.keepAwake", .keepAwake, .ongoing, readout: .text("Awake")))
        let on = try #require(controller.content.quickActions.first { $0.id == "control.keepAwake" })
        #expect(on.title == "Keep awake" && on.isOn == true && on.isFilled)
        // Keep awake is the primary now, with its own face: no second keep-awake button.
        #expect(!controller.content.actions.contains { $0.id == "control.keepAwake" })
        // Running a quick action collapses the Island.
        #expect(surface.last?.mode.isExpanded == true)
        let action = try #require(controller.content.actions.first ?? controller.content.quickActions.first)
        action.run()
        #expect(surface.last?.mode.isExpanded == false)
        controller.stop()
    }

    /// C12 (view side): a notice without actions never shows the quick actions under it.
    @Test func noQuickActionsUnderANotice() {
        h.verbs.register(Verb(id: "time.startTimer", title: "Timer", feature: .time,
                              parameters: [VerbParameter(name: "duration", title: "Duration", kind: .duration)],
                              effect: .benign, describe: { _ in "" }, run: { _, _ in .done(nil) }))
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("notice.readout.full", .notice, .ongoing))
        #expect(surface.last?.mode.isExpanded == false)        // a notice never opens it
        surface.openCard()
        #expect(surface.last?.mode.isExpanded == true)
        #expect(!controller.content.quickActions.isEmpty)
        #expect(controller.content.actions.isEmpty)
        controller.stop()
    }

    /// B8: other running activities show as rows in the expanded Island, with their actions.
    @Test func trayRowsListOtherRunningActivities() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        h.activities.post(Activity(id: "control.keepAwake", kind: .keepAwake, lifetime: .ongoing,
                                   glyph: ActivityGlyph(symbol: "cup.and.saucer"), readout: .text("Awake"),
                                   title: "Keeping awake",
                                   actions: [ActivityAction(id: "stop", title: "Stop", symbol: "xmark") {}]))
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        surface.openCard()
        let rows = controller.content.trayRows
        #expect(rows.count == 2)
        #expect(rows.count <= IslandConstants.maxTrayRows)
        #expect(!rows.contains { $0.id == controller.content.presentation.primary?.id })
        #expect(rows.first { $0.id == "control.keepAwake" }?.actions.map(\.title) == ["Stop"])
        guard case .expanded(let height, let side, _) = surface.last?.mode ?? .closed else {
            Issue.record("expected expanded")
            return
        }
        var layout = controller.content.expandedLayout(topInset: surface.display.geometry.neckHeight, shapeWidth: surface.display.geometry.expandedShapeWidth(side: side), ear: 12)
        #expect(height == layout.height)                          // the layout the view draws
        layout.trayRows = 0
        #expect(height > layout.height)                           // room for the rows
        controller.stop()
    }

    /// B20: with no notched display the pill follows the main display when it changes.
    @Test func thePillFollowsTheMainDisplay() {
        let a = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)
        var b = plainScreen(CGRect(x: 1920, y: 0, width: 1920, height: 1080), id: 8, isMain: false)
        h.system.screens = [a, b]
        let controller = h.makeController()
        controller.start()
        #expect(controller.displayModels.map(\.screen.id) == [7])
        var a2 = a
        a2.isMain = false
        b.isMain = true
        h.system.screens = [a2, b]
        h.system.send(.appActivated)
        #expect(controller.displayModels.map(\.screen.id) == [8])
        controller.stop()
    }

    @Test func expandedShowsTheBatteryWhileNothingElseHappens() {
        h.hub.publish("battery.percent", .number(64))
        let controller = h.makeController()
        controller.start()
        surface.openCard()
        let face = controller.content.expandedFace
        #expect(face?.title == "Battery")
        #expect(face?.value == .text("64%"))
        controller.stop()
    }

    // MARK: Review round (lead's findings)

    /// Finding 2: hovering a wing opened the Island into a shape whose band part was only the
    /// notch, so the resting pointer was outside it: closed after 0.35 s, the wings came back
    /// under the pointer, and it opened again (a ~0.6 s flicker loop).
    @Test func aPointerRestingOnAWingStaysInsideAfterTheIslandOpens() throws {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 1150)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        let wings = surface.display.mode
        guard case .wings = wings else {
            Issue.record("expected wings, got \(wings)")
            return
        }
        let collapsed = surface.display.geometry.rect(for: wings)
        let resting = CGPoint(x: collapsed.maxX - 4, y: notch.midY)      // on the value, near the outer edge
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        surface.events.openDetails()                 // hover opens the bar; the chevron the card
        let open = try #require(surface.last?.mode)
        #expect(open.isExpanded)
        // Settle the real pointer position against what is now drawn: still inside, no exit.
        #expect(surface.display.geometry.visibleRects(for: open).contains { $0.contains(resting) })
        #expect(surface.display.geometry.acceptsMouse(resting, mode: open))
        controller.stop()
    }

    /// Finding 5: an auto-hidden menu bar on a normal desktop is not full screen. Ongoing
    /// activities still show and hover works; only idle faces hide.
    @Test func anAutoHiddenBarStillShowsOngoingActivitiesAndHover() {
        h.system.menuBarAutoHides = true
        h.system.windows = [IslandWindowInfo(number: 40, layer: 0, bounds: CGRect(x: 100, y: 80, width: 900, height: 600),
                                             ownerPID: 77, ownerName: "Notes")]
        let controller = h.makeController()
        controller.start()
        #expect(surface.last?.visible == true)                   // S2: the bare notch stays, so it can be hovered
        #expect(surface.last?.mode == .closed)
        controller.fallbackText = "21.6W 41°C 82%"
        #expect(surface.last?.visible == true)
        #expect(surface.last?.mode == .closed)                   // an idle face hides with the bar
        // The bar slides in (the pointer at the top edge): still auto-hidden, nothing flashes in.
        h.system.addStatusItem(x: 1150)
        h.system.send(.appsChanged)
        #expect(surface.last?.mode == .closed)
        h.activities.post(islandActivity("control.keepAwake", .keepAwake, .ongoing, readout: .text("Awake")))
        #expect(surface.last?.visible == true)                   // keep awake is not live, but shows here
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(surface.display.hovered)                         // hover works: the affordance
        #expect(surface.last?.mode.isExpanded == false)          // never the card on hover
        surface.events.clicked()
        #expect(surface.last?.mode.isExpanded == true)           // the bar cannot show: a click opens the card
        controller.stop()
    }

    @Test func aFullScreenSpaceStillHidesOngoingActivities() {
        h.system.menuBarAutoHides = true
        // The frontmost app fills the display under the notch band: full screen, not auto-hide.
        h.system.windows = [IslandWindowInfo(number: 41, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                             ownerPID: 77, ownerName: "Keynote")]
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("control.keepAwake", .keepAwake, .ongoing, readout: .text("Awake")))
        #expect(surface.last?.visible == false)
        controller.stop()
    }

    /// Finding 6: the window list read at a Space change can catch the full-screen animation
    /// half way; one more read 0.5 s later settles it. One one-shot, cancelled by the next event.
    @Test func aSpaceChangeReadsTheWindowListOnceMoreWhenTheAnimationSettles() {
        h.system.addStatusItem(x: 1150)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        #expect(surface.last?.visible == true)
        h.system.send(.spaceChanged)                             // still mid-animation: the bar is there
        #expect(controller.diagnostics.oneShotsPending == 2)     // the settle read and the 2 s live re-read
        h.system.windows = [IslandWindowInfo(number: 42, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                             ownerPID: 77, ownerName: "Keynote")]
        h.scheduler.advance(by: 0.49)
        #expect(surface.last?.visible == true)
        h.scheduler.advance(by: 0.01)
        #expect(surface.last?.visible == false)                  // now seen as full screen
        #expect(controller.diagnostics.oneShotsPending == 0)     // and nothing repeats
        // S3: an app launching or quitting leaves a pending re-read alone; a display change cancels it.
        h.system.send(.spaceChanged)
        h.system.send(.appsChanged)
        #expect(controller.diagnostics.oneShotsPending == 1)
        h.system.send(.screensChanged)
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    /// S3: switching to a full-screen app sends the Space change and then the activation; the
    /// activation used to cancel the settle read, so the half-way reading stuck. Both re-arm it.
    @Test func anActivationAfterASpaceChangeStillReadsWhenTheAnimationSettles() {
        h.system.addStatusItem(x: 1150)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        h.system.send(.spaceChanged)
        h.scheduler.advance(by: 0.2)
        h.system.send(.appActivated)                             // the app comes forward mid-animation
        #expect(controller.diagnostics.oneShotsPending == 2)     // the settle read and the 2 s live re-read
        h.system.windows = [IslandWindowInfo(number: 42, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                             ownerPID: 77, ownerName: "Keynote")]
        h.scheduler.advance(by: 0.49)
        #expect(surface.last?.visible == true)
        h.scheduler.advance(by: 0.01)
        #expect(surface.last?.visible == false)                  // full screen, seen once it settled
        #expect(controller.diagnostics.oneShotsPending == 0)
        // Suspending cancels it too.
        h.system.send(.appActivated)
        h.power.isScreenAsleepOrLocked = true
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    /// N1: with the bar set to hide, a zoomed window fills the display like a full-screen app;
    /// Accessibility tells them apart, so a zoomed window keeps the Island (and hover).
    @Test func aZoomedWindowWithAnAutoHiddenBarKeepsTheIsland() {
        h.system.menuBarAutoHides = true
        h.system.windows = [IslandWindowInfo(number: 41, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923),
                                             ownerPID: 77, ownerName: "Safari")]
        h.system.focusedWindowFullScreen = false
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        #expect(surface.last?.visible == true)
        h.system.focusedWindowFullScreen = true                  // now really full screen
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == false)
        controller.stop()
    }

    /// N2: without separate Spaces a secondary display never has a menu bar; that is not full
    /// screen, so its Island shows what the others show.
    @Test func aDisplayWithoutAMenuBarIsNotFullScreen() {
        let external = plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7)
        h.system.screens = [defaultBuiltIn, external]
        h.system.screensHaveSeparateSpaces = false
        h.settings.set(.islandDisplay, .all)
        h.system.addStatusItem(x: 1150)                          // the built-in display's bar
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        #expect(h.surfaces.live.count == 2)
        #expect(h.surfaces.live.allSatisfy { $0.last?.visible == true })
        controller.stop()
    }

    /// N3: an in-place geometry change (the menu bar auto-hiding moves the pill's display band)
    /// reaches the panel even when the mode is the same: the state carries the geometry.
    @Test func anInPlaceGeometryChangeReachesThePanel() throws {
        var screen = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)
        h.system.screens = [screen]
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("claude.streaming", .claude, .ongoing))
        let before = try #require(surface.last)
        screen.visibleFrame = screen.frame                       // the bar auto-hides: no band reserved
        h.system.screens = [screen]
        h.system.send(.screensChanged)
        let after = try #require(surface.last)
        #expect(after.mode == before.mode)
        #expect(after != before)                                 // a live panel would apply it
        #expect(after.geometry == IslandGeometry(screen: screen))
        #expect(after.geometry.rect(for: after.mode).maxY > before.geometry.rect(for: before.mode).maxY)   // the pill moved up
        controller.stop()
    }

    /// Nit: the quick timer names the timer it starts as the button reads, "5-Minute Timer".
    @Test func theQuickTimerNamesItsTimer() async throws {
        let received = ParamsBox()
        h.verbs.register(Verb(id: "time.startTimer", title: "Timer", feature: .time,
                              parameters: [VerbParameter(name: "duration", title: "Duration", kind: .duration),
                                           VerbParameter(name: "name", title: "Name", kind: .text, isRequired: false)],
                              effect: .benign, describe: { _ in "" },
                              run: { params, _ in received.params = params; return .done(nil) }))
        let controller = h.makeController()
        controller.start()
        surface.openCard()
        let timer = try #require(controller.content.quickActions.first { $0.id == "time.startTimer" })
        #expect(timer.title == "5-Minute Timer")
        timer.run()
        for _ in 0..<200 where received.params == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(received.params?["name"] == .text("5-Minute Timer"))
        controller.stop()
    }

    /// Nit: answering a notice (Dismiss) after the bus already let it go left it in the wings
    /// until its echo ran out; the Island now ends it at once.
    @Test func answeringANoticeEndsItOnTheIslandAtOnce() throws {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Activity(id: "notice.saved", kind: .notice, lifetime: .ongoing,
                                   glyph: ActivityGlyph(symbol: "checkmark"), readout: .none, title: "Saved",
                                   subtitle: "Saved", actions: [ActivityAction(id: "d", title: "Dismiss", symbol: "") {}]))
        #expect(controller.content.presentation.primary?.id == "notice.saved")
        let dismiss = try #require(controller.content.actions.first)
        dismiss.run()                                            // the bus is not told (as after expiry)
        #expect(controller.content.presentation.primary?.id != "notice.saved")
        #expect(surface.last?.mode.isExpanded == false)
        controller.stop()
    }

    /// Nit: a new visible frame (Dock shown, bar auto-hidden) updates the geometry in place: no
    /// teardown, no flicker.
    @Test func aVisibleFrameChangeDoesNotRebuildTheIsland() {
        let controller = h.makeController()
        controller.start()
        let first = surface
        var screen = defaultBuiltIn
        screen.visibleFrame = CGRect(x: 0, y: 80, width: 1470, height: 843)   // the Dock came up
        h.system.screens = [screen]
        h.system.send(.screensChanged)
        h.system.send(.appActivated)
        #expect(h.surfaces.made.count == 1)
        #expect(!first.tornDown)
        #expect(first.display.screen.visibleFrame == screen.visibleFrame)
        controller.stop()
    }

    /// B7: the pill on a display without a notch shows live activities, not the idle readout.
    @Test func thePillLeavesOutTheIdleReadout() {
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        let controller = h.makeController()
        controller.start()
        controller.fallbackText = "21.6W 41°C 82%"
        #expect(surface.last?.mode == .closed)
        #expect(surface.last?.shown == false)
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.5), readout: .level(0.5)))
        #expect(surface.last?.shown == true)
        controller.stop()
    }

    /// Nit: when something else is primary, the readout that moved to the Island is still in
    /// the expanded view.
    @Test func theMovedReadoutShowsWhenExpandedWhateverIsPrimary() throws {
        let controller = h.makeController()
        controller.start()
        controller.fallbackText = "21.6W 41°C 82%"
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        surface.openCard()
        #expect(controller.content.idleReadout == "21.6W 41°C 82%")
        guard case .expanded(let height, let side, _) = try #require(surface.last).mode else {
            Issue.record("expected expanded")
            return
        }
        var layout = controller.content.expandedLayout(topInset: surface.display.geometry.neckHeight, shapeWidth: surface.display.geometry.expandedShapeWidth(side: side), ear: 12)
        #expect(layout.readoutLine != nil)
        #expect(height == layout.height)
        layout.readoutLine = nil
        #expect(height > layout.height)                          // room for the readout line
        controller.stop()
    }
}

/// What a fake verb received.
@MainActor final class ParamsBox {
    var params: [String: VerbValue]?
}
