import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// C1 in real time: while the Island shows a shape the menu bar's spans size, the window list is
/// read again every 2 s (fake clock), so something macOS puts in the menu bar without any event
/// qalm sees is given way to, both sides equally; while closed, on the pill or in full screen
/// nothing is read.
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
}
