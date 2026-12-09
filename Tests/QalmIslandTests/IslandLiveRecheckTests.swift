import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// C1 in real time: while the Island is out, the window list is read again every 2 s (fake
/// clock), so something macOS puts in the menu bar without any event qalm sees is given way to,
/// both sides equally; while closed or idle nothing is read.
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
        #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 0.5)   // both sides equally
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
}
