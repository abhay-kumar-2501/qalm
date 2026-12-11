import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// C1 in real time: while the Island shows a shape the menu bar's spans size, the window list is
/// read again 2 s after the last read (fake clock) while a shape shows beside the notch, so
/// something macOS puts in the menu bar without any event qalm sees is given way to, both sides
/// equally; only the bare notch waiting for room backs off (4, 8, then every 15 s) while nothing
/// changes; while closed, on the pill or in full screen nothing is read.
@MainActor @Suite struct IslandLiveRecheckTests {
    static let keepAwake = IslandSymmetryPropertyTests.kinds[4]
    let interval = IslandConstants.liveRecheckInterval

    @Test func nothingIsReadWhileTheIslandIsClosed() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live[0].display.mode == .closed)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval * 10)
        #expect(h.system.windowReads == reads)
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    @Test func anItemThatAppearsWithoutAnEventShrinksTheOpenBarOnBothSides() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        let surface = h.surfaces.live[0]
        surface.events.clicked()                                   // the bar along the bezel
        guard case .bezel(let before) = surface.display.mode else {
            Issue.record("expected the bar, got \(surface.display.mode)")
            return
        }
        let geometry = surface.display.geometry
        let notch = try #require(geometry.notch)
        // A status item lands 60 pt right of the notch; macOS sends nothing qalm listens to.
        h.system.addStatusItem(x: notch.maxX + 60)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval - 0.1)
        #expect(surface.display.mode == .bezel(before))             // not yet read
        h.scheduler.advance(by: 0.1)
        #expect(h.system.windowReads == reads + 1)                   // one read per tick
        guard case .bezel(let after) = surface.display.mode else {
            Issue.record("expected the bar, got \(surface.display.mode)")
            return
        }
        #expect(after.side == 60 - IslandConstants.occupancyMargin && after.side < before.side)
        let rect = geometry.rect(for: surface.display.mode)
        #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) < 1e-6)   // both sides equally
        #expect(rect.maxX <= notch.maxX + 60 - IslandConstants.occupancyMargin)
        // It keeps reading while the bar is out.
        h.scheduler.advance(by: interval * 3)
        #expect(h.system.windowReads == reads + 4)
        controller.stop()
        #expect(controller.diagnostics == .off)
    }

    @Test func readingStopsWhenTheIslandCloses() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        #expect(!h.surfaces.live[0].display.mode.isClosed)
        h.scheduler.advance(by: interval)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval)
        #expect(h.system.windowReads == reads + 1)                   // live wings: read every 2 s
        h.activities.end(id: Self.keepAwake.id)
        #expect(h.surfaces.live[0].display.mode.isClosed)
        let closedReads = h.system.windowReads
        h.scheduler.advance(by: interval * 10)
        #expect(h.system.windowReads == closedReads)                 // closed: no poll
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    /// The reported case: a privacy indicator appears beside the wings with no event qalm sees
    /// (screen recording, location). On the next re-check both wings stop short of it equally, or,
    /// with under `liveWingMinimum` left, the Island falls back to the notch. Never covered after
    /// the read, for a live activity's wings and the idle readout's.
    @Test(arguments: [(60, false), (30, false), (60, true), (30, true)] as [(CGFloat, Bool)])
    func anIndicatorThatAppearsWithoutAnEventIsGivenWayToSymmetrically(offset: CGFloat, idle: Bool) throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        if idle { controller.fallbackText = "21.6W 41°C" } else { h.activities.post(Self.keepAwake) }
        let surface = h.surfaces.live[0]
        guard case .wings = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        let geometry = surface.display.geometry
        let notch = try #require(geometry.notch)
        let indicator = privacyIndicator(x: notch.maxX + offset)
        h.system.windows.append(indicator)
        #expect(geometry.rect(for: surface.display.mode).maxX > indicator.bounds.minX)   // covered until re-read
        h.scheduler.advance(by: interval)
        let mode = surface.display.mode
        let rect = geometry.rect(for: mode)
        #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) < 1e-6)        // both sides equally
        #expect(rect.maxX <= indicator.bounds.minX - IslandConstants.indicatorClearance)
        if offset == 30 {
            #expect(mode == .closed)                                                    // notch-only
        } else if !idle {
            // The live wings keep exactly the room the indicator leaves (the readout's own widths are fixed).
            guard case .wings(let wings) = mode else {
                Issue.record("expected wings, got \(mode)")
                return
            }
            #expect(wings.side == offset - IslandConstants.indicatorClearance - IslandConstants.peekTopRadius)
        }
        controller.stop()
    }

    /// A click or the hover dwell opens the bar: the window list is read first, so the bar opens
    /// at a width that leaves an item that came without an event clear.
    @Test(arguments: [false, true])
    func theBarOpensAtAFreshWidth(hover: Bool) throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        let surface = h.surfaces.live[0]
        let notch = try #require(surface.display.geometry.notch)
        h.system.addStatusItem(x: notch.maxX + 90)
        if hover {
            surface.events.entered()
            h.scheduler.advance(by: IslandConstants.hoverDwell)
        } else {
            surface.events.clicked()
        }
        guard case .bezel(let bar) = surface.display.mode else {
            Issue.record("expected the bar, got \(surface.display.mode)")
            return
        }
        #expect(bar.side == 90 - IslandConstants.occupancyMargin)
        controller.stop()
    }

    /// A click plans on a fresh read: an item that came without an event, right beside the notch,
    /// leaves the bar no room, so the click opens the card (on the stale read it would pick the bar).
    @Test func aClickPlansOnAFreshRead() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        let surface = h.surfaces.live[0]
        let notch = try #require(surface.display.geometry.notch)
        h.system.addStatusItem(x: notch.maxX + 30)
        let reads = h.system.windowReads
        surface.events.clicked()
        #expect(h.system.windowReads > reads)                        // read before the click was planned
        #expect(surface.display.mode.isExpanded, "got \(surface.display.mode)")
        controller.stop()
    }

    /// The re-check ends with the last notched display: nothing is read after it goes away.
    @Test func theRecheckStopsWhenTheOnlyNotchedDisplayGoesAway() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        #expect(!h.surfaces.live[0].display.mode.isClosed)
        let before = h.system.windowReads
        h.scheduler.advance(by: interval)
        #expect(h.system.windowReads == before + 1)                   // the re-check is running
        h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), id: 7, isMain: true)]
        h.system.primaryScreenHeight = 1080
        h.system.send(.screensChanged)
        h.scheduler.advance(by: 1)                                    // the display change's own settling reads
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval * 10)
        #expect(h.system.windowReads == reads, "the re-check kept reading")
        controller.stop()
    }

    @Test func theRecheckStaysOffWithAnAutoHiddenMenuBar() {
        let h = IslandHarness()
        h.system.menuBarAutoHides = true
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval * 10)
        #expect(h.system.windowReads == reads)
        controller.stop()
    }

    @Test func nothingIsReadOnThePillOrInFullScreen() {
        // A display without a notch: the pill has no spans.
        do {
            let h = IslandHarness()
            h.system.screens = [plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)]
            h.system.primaryScreenHeight = 1080
            let controller = h.makeController()
            controller.start()
            h.activities.post(Self.keepAwake)
            #expect(!h.surfaces.live[0].display.mode.isClosed)
            let reads = h.system.windowReads
            h.scheduler.advance(by: interval * 5)
            #expect(h.system.windowReads == reads, "pill")
            controller.stop()
        }
        // Full screen: the menu bar is hidden and its spans are kept, not re-read.
        do {
            let h = IslandHarness()
            h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                     ownerPID: 77, ownerName: "Game"))
            let controller = h.makeController()
            controller.start()
            h.activities.post(Self.keepAwake)
            let reads = h.system.windowReads
            h.scheduler.advance(by: interval * 5)
            #expect(h.system.windowReads == reads, "full screen")
            controller.stop()
        }
    }

    // MARK: Backoff (final audit B, item 7): never-cover wins

    let backoff = IslandController.liveRecheckBackoff

    /// Live wings, then an indicator 30 pt from the notch leaves no room: the bare notch, waiting
    /// for room (the spans still decide whether wings come back).
    private func notchOnly(_ h: IslandHarness) throws {
        h.activities.post(Self.keepAwake)
        let notch = try #require(h.surfaces.live[0].display.geometry.notch)
        let indicator = privacyIndicator(x: notch.maxX + 30)
        h.system.windows.append(indicator)
        h.scheduler.advance(by: interval)
        #expect(h.surfaces.live[0].display.mode == .closed)
    }

    /// The bare notch with the backoff at its cap.
    private func atCap(_ h: IslandHarness, _ controller: IslandController) throws {
        try notchOnly(h)
        for wait in backoff { h.scheduler.advance(by: wait) }
        #expect(controller.liveRecheckWait == backoff.last)
    }

    @Test func whileWingsShowTheRecheckStaysAt2Seconds() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        guard case .wings = h.surfaces.live[0].display.mode else {
            Issue.record("expected wings, got \(h.surfaces.live[0].display.mode)")
            return
        }
        let reads = h.system.windowReads
        for step in 0..<30 {
            #expect(controller.liveRecheckWait == interval, "step \(step)")
            h.scheduler.advance(by: interval)
        }
        #expect(h.system.windowReads == reads + 30)                  // 30 unchanged reads, still 2 s apart
        controller.stop()
    }

    @Test func theBareNotchBacksOffTo15SecondsWhileNothingChanges() throws {
        #expect(backoff == [2, 4, 8, 15])
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try notchOnly(h)
        for (step, wait) in (backoff + [15, 15]).enumerated() {
            #expect(controller.liveRecheckWait == wait, "step \(step)")
            let reads = h.system.windowReads
            h.scheduler.advance(by: wait - 0.01)
            #expect(h.system.windowReads == reads, "read early at step \(step)")
            h.scheduler.advance(by: 0.01)
            #expect(h.system.windowReads == reads + 1, "no read at step \(step)")
        }
        let reads = h.system.windowReads
        h.scheduler.advance(by: 3600)
        #expect((reads + 239...reads + 240).contains(h.system.windowReads))
        controller.stop()
    }

    /// A shape coming out beside the notch mid-backoff (the clicked card) is back at 2 s at once.
    @Test func aShapeBesideTheNotchMidBackoffIsBackAt2Seconds() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try atCap(h, controller)
        h.surfaces.live[0].events.clicked()                          // no room for the bar: the card
        #expect(h.surfaces.live[0].display.mode.isExpanded)
        #expect(controller.liveRecheckWait == interval)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval * 5)
        #expect(h.system.windowReads == reads + 5)
        controller.stop()
    }

    @Test(arguments: ["app", "appLaunched", "screen", "activity", "activityEnded"])
    func eachTriggerStartsTheBackoffAgain(_ trigger: String) throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        if trigger == "activityEnded" { h.activities.post(IslandSymmetryPropertyTests.kinds[3]) }   // a timer too
        try atCap(h, controller)
        switch trigger {
        case "app": h.system.send(.appActivated)
        case "appLaunched": h.system.send(.appsChanged)
        case "screen": h.system.send(.screensChanged)
        case "activity": h.activities.post(IslandSymmetryPropertyTests.kinds[3])               // a timer starts
        default: h.activities.end(id: IslandSymmetryPropertyTests.kinds[3].id)
        }
        #expect(controller.liveRecheckWait == interval, "\(trigger)")
        // Past the trigger's own settling read (an activation's), exactly one re-check read in 2 s.
        h.scheduler.advance(by: IslandConstants.spaceSettle)
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval)
        #expect(h.system.windowReads == reads + 1, "\(trigger)")
        controller.stop()
    }

    /// A reset while the 15 s re-check is pending replaces it: the next read is 2 s after the
    /// trigger's read, the backoff runs again from there, and the old 15 s one never fires on its own.
    @Test func aResetReplacesThePending15SecondRecheck() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try atCap(h, controller)
        h.scheduler.advance(by: 5)                                    // the old one is due 10 s from here
        #expect(controller.liveRecheckWait == backoff.last)
        h.system.send(.appsChanged)                                   // reads at once, resets
        let reads = h.system.windowReads
        h.scheduler.advance(by: interval)
        #expect(h.system.windowReads == reads + 1)                    // at 2 s
        h.scheduler.advance(by: 14.5 - interval)
        #expect(h.system.windowReads == reads + 3)                    // at 2, 6 and 14 s; none at 10 s
        controller.stop()
    }

    /// Two notched displays, wings on one and the bare notch on the other (either way round): the
    /// wings keep the re-check at 2 s, whichever display they are on.
    @Test(arguments: [0, 1])
    func wingsOnAnyDisplayKeepTheRecheckAt2Seconds(bareDisplay: Int) throws {
        let h = IslandHarness()
        var second = notchedScreen(width: 1470, height: 956, notchMinX: 646, notchWidth: 179, safeTop: 32, band: 33,
                                   origin: CGPoint(x: 1470, y: 0))
        second.id = 2
        second.isMain = false
        h.system.screens = [defaultBuiltIn, second]
        h.system.addStatusItem(x: 1470 + 1400)                       // the second display's bar is on screen
        h.settings.set(.islandDisplay, .all)
        h.system.menuEdge = IslandMenuTitles(maxX: 646 - 69, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.keepAwake)
        #expect(h.surfaces.live.count == 2)
        // An indicator 30 pt right of one display's notch: that one is the bare notch.
        let offset: CGFloat = bareDisplay == 0 ? 0 : 1470
        h.system.windows.append(privacyIndicator(x: offset + 825 + 30))
        h.scheduler.advance(by: interval)
        let modes = h.surfaces.live.map(\.display.mode)
        #expect(modes[bareDisplay] == .closed, "\(modes)")
        guard case .wings = modes[1 - bareDisplay] else {
            Issue.record("expected wings on display \(1 - bareDisplay), got \(modes)")
            return
        }
        let reads = h.system.windowReads
        for step in 0..<10 {
            #expect(controller.liveRecheckWait == interval, "step \(step)")
            h.scheduler.advance(by: interval)
        }
        #expect(h.system.windowReads == reads + 10)
        controller.stop()
    }

    /// A re-post that only changes a value (a charging percentage tick) is no change.
    @Test func aValueTickDoesNotResetTheBackoff() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try atCap(h, controller)
        var tick = Self.keepAwake
        tick.readout = .text("Awake 2")
        h.activities.post(tick)
        #expect(controller.liveRecheckWait == backoff.last)
        controller.stop()
    }

    /// A re-read that finds different spans starts again at 2 s; the same spans move it on.
    @Test func aChangedReadResetsTheBackoff() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try atCap(h, controller)
        let notch = try #require(h.surfaces.live[0].display.geometry.notch)
        // The indicator moves nearer (no event): still the bare notch, but different spans.
        h.system.windows.removeAll { $0.number == 700 }
        h.system.windows.append(privacyIndicator(x: notch.maxX + 20))
        h.scheduler.advance(by: backoff.last!)
        #expect(h.surfaces.live[0].display.mode == .closed)
        #expect(controller.liveRecheckWait == interval)              // changed: back to 2 s
        h.scheduler.advance(by: interval)
        #expect(controller.liveRecheckWait == backoff[1])            // the same again: 4 s
        controller.stop()
    }

    @Test func noRecheckIsScheduledWhenNothingDependsOnTheSpans() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        #expect(controller.liveRecheckWait == nil)                   // closed, nothing to show
        h.activities.post(Self.keepAwake)
        #expect(controller.liveRecheckWait == interval)
        h.activities.end(id: Self.keepAwake.id)
        #expect(controller.liveRecheckWait == nil)                   // closed again
        #expect(controller.diagnostics.oneShotsPending == 0)
        controller.stop()
    }

    @Test func nothingIsLeftPendingAfterStop() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        try atCap(h, controller)
        controller.stop()
        #expect(controller.liveRecheckWait == nil)
        #expect(controller.diagnostics == .off)
        let reads = h.system.windowReads
        h.scheduler.advance(by: 60)
        #expect(h.system.windowReads == reads)
    }
}
