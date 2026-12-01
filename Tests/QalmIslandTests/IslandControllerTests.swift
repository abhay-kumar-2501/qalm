import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The running Island with fake windows and system: spec 6.2, 6.3, 6.5 and 6.6 items 9 to 13.
@MainActor @Suite struct IslandControllerTests {
    let h = IslandHarness()

    var surface: FakeSurface { h.surfaces.live[0] }

    // MARK: Windows

    @Test func startPlacesTheIslandOnTheNotchDisplay() throws {
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live.count == 1)
        let state = try #require(surface.last)
        #expect(state.visible)
        #expect(state.trayFrame == nil)
        #expect(surface.display.geometry.core == CGRect(x: 646, y: 924, width: 179, height: 32))
        let diagnostics = controller.diagnostics
        #expect(diagnostics.windowsOnScreen == 2)
        #expect(diagnostics.listenersInstalled > 0)
        let only = surface
        controller.stop()
        #expect(only.tornDown)
        #expect(h.surfaces.live.isEmpty)
        #expect(controller.diagnostics == .off)
    }

    @Test func idleCostsNoLiveOrFastTierAndTilesAreLiveOnlyWhileExpanded() {
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.load.timedTiers.isSubset(of: [.ambient]))
        #expect(h.hub.activeDemand(for: "cpu.load.perCore") == .ambient)
        #expect(h.hub.activeDemand(for: "battery.percent") == .passive)
        #expect(h.scheduler.pending == 0)                       // idle: not a single one-shot
        surface.events.clicked()                                 // pin the tray
        #expect(h.hub.activeDemand(for: "power.systemLoad") == .live)
        #expect(h.hub.load.timedTiers.contains(.live))
        #expect(surface.last?.trayFrame != nil)
        surface.events.clicked()                                 // close it
        #expect(h.hub.activeDemand(for: "power.systemLoad") == .passive)   // the power source only listens
        #expect(!h.hub.load.timedTiers.contains(.live))
        controller.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func hoverExpandsTheTrayAndLeavingCollapsesIt() throws {
        let controller = h.makeController()
        controller.start()
        surface.events.entered(.core)
        h.scheduler.advance(by: 0.15)
        let tray = try #require(surface.last?.trayFrame)
        #expect(tray.maxY == 923)
        #expect(tray.width == 380)
        #expect(tray.height >= 96 && tray.height <= 188)
        #expect(controller.content.tiles.map(\.label) == ["PWR", "SOC", "CPU", "NET"])
        surface.events.exited(.core)
        h.scheduler.advance(by: 0.4)
        #expect(surface.last?.trayFrame == nil)
        controller.stop()
    }

    @Test func activityDrivesTheWingsWithOneDeadline() throws {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6), readout: .level(0.5)))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        let plan = surface.display.plan
        #expect(plan.left?.role == .content && plan.right?.role == .content)
        h.scheduler.advance(by: 1.6)
        #expect(controller.content.presentation.isIdle)
        #expect(h.scheduler.pending == 0)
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

    @Test func rightWingFollowsTheStatusItemsAndDropsWhenThereIsNoRoom() {
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        #expect(surface.display.plan.right?.width == 40)
        h.system.windows.removeAll()
        h.system.addStatusItem(x: 850)                   // 25 pt free: 17 pt after the margin
        h.system.send(.appsChanged)
        #expect(surface.display.plan.right == nil)
        controller.stop()
    }

    @Test func leftWingUsesTheFrontmostAppsMenuEdge() {
        h.system.menuEdge = IslandMenuEdge(maxX: 620, cgY: 0)   // 26 pt free: 18 after the margin
        h.system.addStatusItem(x: 1001)
        let controller = h.makeController()
        controller.start()
        #expect(h.system.menuReads == 1)
        #expect(surface.display.plan.left == nil)
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        h.system.send(.appActivated)
        #expect(h.system.menuReads == 2)
        #expect(surface.display.plan.left?.width == 40)
        controller.stop()
    }

    @Test func transientWithoutRoomMovesToThePeekTab() {
        h.system.menuEdge = IslandMenuEdge(maxX: 640, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("power.plug", .power, .transient(seconds: 4), readout: .text("67 W")))
        #expect(surface.display.plan.peek)
        #expect(surface.display.visualState == .peek)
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
        #expect(h.hub.activeDemand(for: "cpu.load.perCore") == nil)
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
        #expect(h.surfaces.live[0].last?.pillVisible == true)
        h.scheduler.advance(by: 1.6)
        #expect(h.surfaces.live[0].last?.pillVisible == false)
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
        #expect(h.surfaces.live.first { $0.display.geometry.usesPill }?.last?.pillVisible == true)
        controller.stop()
    }

    @Test func hideWhileSharingReachesTheWindows() {
        let controller = h.makeController()
        controller.start()
        #expect(surface.last?.hideWhileSharing == false)
        h.settings.set(.islandHideWhileSharing, true)
        #expect(surface.last?.hideWhileSharing == true)
        controller.stop()
    }

    // MARK: Settings and content

    @Test func noticeOpensTheTrayOnceAndClosesWhenItsTransientEnds() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(islandActivity("notice.readout.full", .notice, .ongoing))
        #expect(surface.last?.trayFrame != nil)
        h.scheduler.advance(by: 8)
        #expect(surface.last?.trayFrame == nil)
        #expect(controller.content.presentation.primary?.id == "notice.readout.full")   // a badge-only primary now
        controller.stop()
    }

    @Test func kindSwitchRemovesItsSourceAndActivities() {
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.activeDemand(for: "audio.output.volume") == .event)
        h.settings.set(.islandKindEnabled(.audio), false)
        #expect(h.hub.activeDemand(for: "audio.output.volume") == nil)
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        #expect(controller.content.presentation.isIdle)
        controller.stop()
    }

    @Test func idleGlyphSettingsAndFallbackText() {
        let controller = h.makeController()
        controller.start()
        h.hub.publish("cpu.load.perCore", .vector([10, 20, 30]))
        #expect(controller.content.coreLoads == [10, 20, 30])
        h.hub.publish("battery.percent", .number(64))
        #expect(controller.content.batteryPercent == 64)
        h.settings.set(.islandRightGlyph, .none)
        #expect(h.hub.activeDemand(for: "cpu.load.perCore") == nil)
        #expect(surface.display.plan.right == nil)
        controller.fallbackText = "⚡21.6W 41°C 82%"
        #expect(surface.display.plan.right != nil)
        controller.stop()
    }

    @Test func aPinnedMetricIsTheIdleGlyphAtTheAmbientTier() throws {
        h.hub.publish("thermal.soc.max", .number(41.23))
        h.settings.set(.islandRightGlyph, .metric("thermal.soc.max"))   // what Telemetry's "Pin to Island" writes
        let controller = h.makeController()
        controller.start()
        #expect(h.hub.activeDemand(for: "thermal.soc.max") == .ambient)
        #expect(h.hub.activeDemand(for: "cpu.load.perCore") == nil)       // the core bars are not shown
        let glyph = try #require(controller.content.metricGlyphs["thermal.soc.max"])
        #expect(glyph.text.contains("41"))
        #expect(glyph.state == .normal)
        let right = try #require(surface.display.plan.right)
        let before = right.width
        h.hub.publish("thermal.soc.max", .number(99.5))                  // a new value, same padded width
        #expect(controller.content.metricGlyphs["thermal.soc.max"]?.text.contains("99") == true)
        #expect(controller.content.metricGlyphs["thermal.soc.max"]?.text.count == glyph.text.count)   // padded
        #expect(surface.display.plan.right?.width == before)
        h.settings.set(.islandRightGlyph, .metric("no.such.metric"))     // a metric the hub lacks: no wing
        #expect(surface.display.plan.right == nil)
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
        controller.stop()
    }
}
