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
        surface.events.clicked()                                 // pin it open
        #expect(surface.last?.mode.isExpanded == true)
        #expect(h.hub.activeDemand(for: "battery.percent") == .passive)   // the battery is only listened to
        #expect(h.hub.activeDemand(for: "power.systemLoad") == .live)     // the live draw, while open only
        surface.events.clicked()                                 // close it
        #expect(surface.last?.mode == .closed)
        #expect(h.hub.load.timedTiers.isEmpty)
        controller.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func hoverOpensFromTheTopOfTheScreenAndLeavingClosesIt() throws {
        let controller = h.makeController()
        controller.start()
        surface.events.entered()
        h.scheduler.advance(by: 0.1)
        let state = try #require(surface.last)
        #expect(state.mode.isExpanded)
        let frame = try #require(surface.panelFrame)
        let shape = surface.display.geometry.rect(for: state.mode)
        #expect(shape.maxY == 956)                              // the top edge is the screen's top
        #expect(shape.contains(notch))                          // one shape, containing the notch
        #expect(shape.width == 419)
        #expect(shape.height >= IslandConstants.expandedMinHeight && shape.height <= IslandConstants.expandedMaxHeight)
        #expect(frame.contains(shape))
        surface.events.exited()
        h.scheduler.advance(by: 0.4)
        #expect(surface.last?.mode == .closed)
        #expect(surface.panelFrame == notch)
        controller.stop()
    }

    @Test func activityMorphsTheShapeAndOneDeadlineClosesIt() throws {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.5), readout: .level(0.5)))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        guard case .wings(let wing, let strip) = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        #expect(strip == IslandConstants.barStrip)               // the level bar under the notch
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(notch.minX - rect.minX == rect.maxX - notch.maxX)   // equal wings
        #expect(wing >= IslandConstants.minimumWing)
        h.scheduler.advance(by: 1.5)
        #expect(controller.content.presentation.isIdle)
        #expect(surface.display.mode == .closed)
        #expect(h.scheduler.pending == 0)
        controller.stop()
    }

    @Test func aHeldKeyUpdatesTheReadoutInPlaceWithoutResizing() throws {
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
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

    @Test func withoutRoomBesideTheNotchTheContentGoesUnderIt() {
        h.system.menuEdge = IslandMenuEdge(maxX: 640, cgY: 0)   // a menu title right at the notch
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("power.plug", .power, .transient(seconds: 4), readout: .text("67 W")))
        #expect(surface.display.mode == .below(ear: 0))
        #expect(surface.display.visualState == .peek)
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(rect.minX == notch.minX && rect.maxX == notch.maxX)   // clear of the menu title
        #expect(rect.maxY == 956)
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

    @Test func wingsFollowTheStatusItemsAndMoveUnderTheNotchWhenThereIsNoRoom() {
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        guard case .wings = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        h.system.windows.removeAll()
        h.system.addStatusItem(x: 850)                   // 25 pt free: 17 pt after the margin
        h.system.send(.appsChanged)
        #expect(surface.display.mode == .below(ear: 7))
        controller.stop()
    }

    @Test func leftRoomComesFromTheFrontmostAppsMenuEdge() {
        h.system.menuEdge = IslandMenuEdge(maxX: 620, cgY: 0)   // 26 pt free: 18 after the margin
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        #expect(h.system.menuReads == 1)
        h.activities.post(islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")))
        #expect(surface.display.mode == .below(ear: 7))
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        h.system.send(.appActivated)
        #expect(h.system.menuReads == 2)
        if case .wings = surface.display.mode {} else { Issue.record("expected wings, got \(surface.display.mode)") }
        controller.stop()
    }

    // MARK: Full screen, lock, displays

    @Test func fullScreenGameHidesTheIslandAndUrgentBecomesANotification() {
        let controller = h.makeController()
        controller.start()
        h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                 ownerPID: 77, ownerName: "Game"))
        h.system.send(.spaceChanged)
        #expect(surface.last?.visible == false)
        #expect(controller.diagnostics.windowsOnScreen == 0)
        h.activities.post(islandActivity("timer.finished.tea", .timer, .transient(seconds: 60), urgency: .urgent))
        #expect(h.notifier.sent.count == 1)
        h.activities.post(islandActivity("timer.finished.tea", .timer, .transient(seconds: 60), urgency: .urgent))
        #expect(h.notifier.sent.count == 1)                     // a re-post is not a second notification
        h.system.windows.removeAll()
        h.system.send(.appActivated)
        #expect(surface.last?.visible == true)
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
        // On by default: a notice must not show up in a screen share unless the user allows it.
        #expect(surface.last?.hideWhileSharing == true)
        h.settings.set(.islandHideWhileSharing, false)
        #expect(surface.last?.hideWhileSharing == false)
        controller.stop()
    }

    // MARK: Settings and content

    @Test func noticeOpensTheIslandOnceAndClosesWhenItsTransientEnds() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("notice.readout.full", .notice, .ongoing))
        #expect(surface.last?.mode.isExpanded == true)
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
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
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
        surface.events.clicked()
        #expect(controller.content.quickActions.map(\.id) == ["time.startTimer", "island.settings"])
        #expect(controller.content.actions.count <= IslandConstants.maxActions)
        controller.stop()
    }

    @Test func expandedShowsTheBatteryWhileNothingElseHappens() {
        h.hub.publish("battery.percent", .number(64))
        let controller = h.makeController()
        controller.start()
        surface.events.clicked()
        let face = controller.content.expandedFace
        #expect(face?.title == "Battery")
        #expect(face?.value == .text("64%"))
        controller.stop()
    }
}
