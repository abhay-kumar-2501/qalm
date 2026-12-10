import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// "Show the readout in the Island": the ladder pins to the Island level and the status item
/// hides; off restores the level from before; a hidden Island always gives the readout back.
@MainActor @Suite struct ReadoutInIslandTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func pinningShowsTheIslandLevelAndUnpinningRestoresThePreviousOne() {
        var ladder = ReadoutLadder(fieldCount: 3)
        ladder.observe(hidden: true, now: t0)                      // crowded one step: compact
        #expect(ladder.level == .compact)
        let pinned = ladder.pinToIsland(true, now: t0)
        #expect(pinned)
        #expect(ladder.level == .island)
        let stepped = ladder.observe(hidden: true, now: t0.addingTimeInterval(1))   // holds still while pinned
        #expect(!stepped)
        #expect(ladder.level == .island)
        let released = ladder.pinToIsland(false, now: t0.addingTimeInterval(2))
        #expect(released)
        #expect(ladder.level == .compact)
    }

    @Test func theSettingOnlyCountsWhileTheIslandIsShown() {
        #expect(MenuBarReadoutController.keepsReadoutInIsland(setting: true, islandVisible: true))
        #expect(!MenuBarReadoutController.keepsReadoutInIsland(setting: true, islandVisible: false))
        #expect(!MenuBarReadoutController.keepsReadoutInIsland(setting: false, islandVisible: true))
        #expect(!MenuBarReadoutController.keepsReadoutInIsland(setting: true, islandVisible: true, canHost: false))
    }

    @Test func theStatusItemStaysWhileTheIslandCannotHostTheReadout() {
        let harness = ReadoutContextHarness()
        let readout = MenuBarReadoutController(context: harness.context, host: .fake())
        readout.islandCanHost = false
        readout.start()
        defer { readout.stop() }
        #expect(!readout.isInIsland && readout.isStatusItemShown)
        readout.islandCanHost = true                  // a notch, or the idle pill, is there
        #expect(readout.isInIsland && !readout.isStatusItemShown)
        readout.islandCanHost = false                 // suspended, shared, full screen, notch-less display
        #expect(!readout.isInIsland && readout.isStatusItemShown)
    }

    @Test func theAppMenuKeepsTheReadoutActionsWhilePinned() {
        let harness = ReadoutContextHarness()
        let readout = MenuBarReadoutController(context: harness.context, host: .fake())
        #expect(readout.fallbackMenuItems.isEmpty)
        readout.start()
        defer { readout.stop() }
        let titles = readout.fallbackMenuItems.map(\.title)
        #expect(titles.contains("Open Mac Stats"))
        #expect(titles.contains("Choose Fields…"))
        readout.islandCanHost = false
        #expect(readout.fallbackMenuItems.isEmpty)
    }

    @Test func onByDefault() {
        #expect(ReadoutContextHarness().settings.get(.islandReadoutInIsland) == true)
    }

    @Test func onHidesTheStatusItemAndOffRestoresIt() {
        let harness = ReadoutContextHarness()
        harness.settings.set(.islandReadoutInIsland, false)
        let readout = MenuBarReadoutController(context: harness.context, host: .fake())
        var placements = 0
        readout.onPlacementChanged = { placements += 1 }
        readout.start()
        defer { readout.stop() }
        #expect(!readout.isInIsland && readout.isStatusItemShown)

        harness.settings.set(.islandReadoutInIsland, true)
        #expect(readout.isInIsland && !readout.isStatusItemShown)
        #expect(placements == 1)

        harness.settings.set(.islandReadoutInIsland, false)
        #expect(!readout.isInIsland && readout.isStatusItemShown)
        #expect(placements == 2)
    }

    @Test func aHiddenIslandGivesTheReadoutBackAndShowingItTakesItAgain() {
        let harness = ReadoutContextHarness()
        let readout = MenuBarReadoutController(context: harness.context, host: .fake())
        readout.start()
        defer { readout.stop() }
        #expect(readout.isInIsland && !readout.isStatusItemShown)     // on by default

        harness.settings.set(.islandVisible, false)
        #expect(!readout.isInIsland && readout.isStatusItemShown)
        harness.settings.set(.islandVisible, true)
        #expect(readout.isInIsland && !readout.isStatusItemShown)
    }

    @Test func survivesARelaunch() {
        let harness = ReadoutContextHarness()
        harness.settings.set(.islandReadoutInIsland, true)   // stored explicitly, as a launch would find it
        let first = MenuBarReadoutController(context: harness.context, host: .fake())
        first.start()
        first.stop()
        let second = MenuBarReadoutController(context: harness.context, host: .fake())   // the next launch, same settings
        second.start()
        defer { second.stop() }
        #expect(second.isInIsland && !second.isStatusItemShown)

        harness.settings.set(.islandVisible, false)
        let third = MenuBarReadoutController(context: harness.context, host: .fake())    // Island off at launch
        third.start()
        defer { third.stop() }
        #expect(!third.isInIsland && third.isStatusItemShown)
    }

    @Test func theFooterIsOneSentence() {
        #expect(IslandMenuBarSettingsView.readoutInIslandFooter == "Frees the space beside the notch for live activities. While one is showing, open the Island to see the readout.")
    }
}

@MainActor @Suite struct IslandReadoutHostTests {
    let h = IslandHarness()

    private func run(_ body: (IslandController, () -> [Bool]) -> Void) {
        let controller = h.makeController()
        var seen: [Bool] = []
        controller.onReadoutHostChange = { seen.append($0) }
        controller.start()
        body(controller) { seen }
        controller.stop()
    }

    @Test func aNotchedMainDisplayHostsTheReadout() {
        run { controller, _ in #expect(controller.canHostReadout) }
    }

    @Test func aNotchlessMainDisplayDoesNotUnlessThePillIsOn() {
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        h.system.primaryScreenHeight = 1080
        h.system.windows.append(IslandWindowInfo(number: 5, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1920, height: 25),
                                                 ownerPID: 1, ownerName: nil))   // the menu bar shows
        run { controller, seen in
            #expect(!controller.canHostReadout)
            h.settings.set(.islandPillWhenIdle, true)
            #expect(controller.canHostReadout)
            h.settings.set(.islandPillWhenIdle, false)
            #expect(!controller.canHostReadout)
            #expect(seen() == [false, true, false])
        }
    }

    @Test func anExternalMainWithTheLidClosedOrTheNotchedDisplayAsideDoesNot() {
        // Clamshell: only the external display, and it is main.
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        run { controller, _ in #expect(!controller.canHostReadout) }
        // Notched built-in display open, but the external one holds the main menu bar.
        var builtIn = defaultBuiltIn
        builtIn.isMain = false
        h.system.screens = [builtIn, plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        run { controller, _ in #expect(!controller.canHostReadout) }
    }

    @Test func displayChangesAreFollowed() {
        run { controller, seen in
            #expect(controller.canHostReadout)
            h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
            h.system.send(.screensChanged)                      // lid closed
            #expect(!controller.canHostReadout)
            h.system.screens = [defaultBuiltIn]
            h.system.send(.screensChanged)                      // lid open again
            #expect(controller.canHostReadout)
            #expect(seen() == [true, false, true])
        }
    }

    @Test func aSuspendedIslandOrOneHiddenFromSharingDoesNot() {
        run { controller, seen in
            h.power.isScreenAsleepOrLocked = true
            #expect(!controller.canHostReadout)
            h.power.isScreenAsleepOrLocked = false
            #expect(controller.canHostReadout)
            h.settings.set(.islandHideWhileSharing, true)
            #expect(!controller.canHostReadout)
            h.settings.set(.islandHideWhileSharing, false)
            #expect(seen() == [true, false, true, false, true])
        }
    }
}

@MainActor @Suite struct IslandRemeasureAfterReadoutHidesTests {
    let h = IslandHarness()

    @Test func spansAreMeasuredAgainAfterTheReadoutHides() {
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        h.system.addStatusItem(x: 825 + 8, width: 179)       // the readout, crowding the right of the notch
        let controller = h.makeController()
        controller.start()
        let idle = controller.diagnostics.oneShotsPending
        h.system.windows = []                                // the readout hid: no status item left
        controller.remeasureStatusItems()
        #expect(controller.diagnostics.oneShotsPending == idle + 1)   // one re-measure queued
        h.scheduler.advance(by: IslandConstants.statusItemsSettle)
        #expect(controller.diagnostics.oneShotsPending == idle)       // read the window list, nothing left
        controller.stop()
    }
}

/// The fixture of the reported Mac: 1470 pt display, notch 646 to 825, Accessibility granted, app
/// menus ending well left of the notch, the status items starting ~120 pt right of the notch once
/// qalm's readout is not among them.
@MainActor @Suite struct ReadoutInIslandFixtureTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }
    var shape: CGRect { surface.display.geometry.rect(for: surface.display.mode) }
    let notch = CGRect(x: 646, y: 924, width: 179, height: 32)

    @Test func withTheReadoutInTheIslandLiveActivitiesGetEqualWings() {
        h.system.accessibilityTrusted = true
        h.system.menuEdge = IslandMenuTitles(maxX: 450, cgY: 0)          // Finder or Safari menus
        h.system.addStatusItem(x: 825 + 120, width: 60)                // first status item, readout not among them
        let controller = h.makeController()
        controller.start()
        let activities = [
            islandActivity("control.keepAwake", .keepAwake, .ongoing, readout: .text("Awake")),
            IslandNeverCoverTests.music,
            islandActivity("privacy.mic", .privacy, .ongoing, readout: .text("Live")),
        ]
        for activity in activities {
            h.activities.post(activity)
            guard case .wings(let wings) = surface.display.mode else {
                Issue.record("\(activity.id): expected wings, got \(surface.display.mode)")
                continue
            }
            #expect(abs(wings.left - wings.right) <= 1, "\(activity.id): \(wings.left) vs \(wings.right)")
            #expect(abs((notch.minX - shape.minX) - (shape.maxX - notch.maxX)) <= 1, "\(activity.id): centered")
            h.activities.end(id: activity.id)
        }
        controller.stop()
    }
}
