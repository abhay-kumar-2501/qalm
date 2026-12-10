import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Review fixes on the never-cover branch: the Accessibility offer waits for real content, the
/// idle recheck stays off while menus force the bare notch, menus are never taken as current
/// after a change, a slow window list is never planned on as if it had landed, and without
/// Accessibility opening still works. Fakes only.
@MainActor @Suite(.timeLimit(.minutes(1))) struct IslandReviewFixesTests {
    let h = IslandHarness()
    var surface: FakeSurface { h.surfaces.live[0] }
    static var music: Activity { IslandNeverCoverTests.music }

    // MARK: Accessibility offer timing

    @Test func contentFromBeforeStartNeverPromptsOnTheFirstWindowsChange() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)
        h.activities.post(Self.music)                       // posted before start
        let controller = h.makeController()
        controller.start()
        h.system.send(.windowsChanged)
        #expect(h.prompt.presented == 0)
        h.activities.post(islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")))
        #expect(h.prompt.presented == 1, "real content after start")
        controller.stop()
    }

    @Test func theFirstUseOfTheIslandAlsoArmsTheOffer() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)
        h.activities.post(Self.music)
        let controller = h.makeController()
        controller.start()
        #expect(h.prompt.presented == 0)
        surface.events.entered()
        #expect(h.prompt.presented == 1)
        controller.stop()
    }

    @Test func anUnansweredPromptGoesOnLockAndComesBackOnUnlock() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(h.prompt.isUp)
        h.power.isScreenAsleepOrLocked = true
        #expect(!h.prompt.isUp)
        #expect(!h.settings.get(.islandAccessibilityAsked), "never answered")
        h.power.isScreenAsleepOrLocked = false
        h.system.send(.appActivated)
        #expect(h.prompt.presented == 2 && h.prompt.isUp)
        h.prompt.pressNotNow()
        h.power.isScreenAsleepOrLocked = true
        h.power.isScreenAsleepOrLocked = false
        h.system.send(.appActivated)
        #expect(h.prompt.presented == 2, "answered: never again")
        controller.stop()
    }

    // MARK: No idle polling while the menus force the notch

    private func rechecks(_ setup: () -> Void) -> Int {
        setup()
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        h.scheduler.advance(by: IslandConstants.liveRecheckInterval * 0.5)
        let before = h.system.windowReads
        h.scheduler.advance(by: IslandConstants.liveRecheckInterval * 6)
        controller.stop()
        return h.system.windowReads - before
    }

    @Test func noRecheckRunsWhenTheMenusLeaveNoRoomAndOneRunsWhenTheyDo() {
        #expect(rechecks { h.system.accessibilityTrusted = false } == 0, "no Accessibility")
        let unread = IslandHarness()
        unread.system.menuEdge = nil
        let controller = unread.makeController()
        controller.start()
        unread.activities.post(Self.music)
        let before = unread.system.windowReads
        unread.scheduler.advance(by: IslandConstants.liveRecheckInterval * 6)
        #expect(unread.system.windowReads == before, "unread menus")
        controller.stop()
        let crowded = IslandHarness()
        crowded.system.menuEdge = IslandMenuTitles(maxX: 640, cgY: 0)     // no room left of the notch
        let second = crowded.makeController()
        second.start()
        crowded.activities.post(Self.music)
        let crowdedBefore = crowded.system.windowReads
        crowded.scheduler.advance(by: IslandConstants.liveRecheckInterval * 6)
        #expect(crowded.system.windowReads == crowdedBefore, "menus reach the notch")
        second.stop()
        let roomy = IslandHarness()
        let third = roomy.makeController()
        third.start()
        roomy.activities.post(Self.music)
        let roomyBefore = roomy.system.windowReads
        roomy.scheduler.advance(by: IslandConstants.liveRecheckInterval * 6)
        #expect(roomy.system.windowReads > roomyBefore, "room for wings: the fallback runs")
        third.stop()
    }

    // MARK: Menus never taken as current after a change

    @Test func aMenuChangeWithNoActivationNarrowsTheWings() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(!surface.display.mode.isClosed)
        h.system.menuEdge = IslandMenuCoverTests.menus(count: 13)          // the app grew its menus
        h.system.send(.frontWindowChanged)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func hoverAndClickReadTheMenusAgainBeforeOpening() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        h.scheduler.advance(by: 1)
        var reads = h.system.menuReads
        h.system.menuEdge = IslandMenuCoverTests.menus(count: 13)
        surface.events.entered()
        #expect(h.system.menuReads == reads + 1)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        reads = h.system.menuReads
        surface.events.clicked()
        #expect(h.system.menuReads == reads + 1)
        controller.stop()
    }

    private func twoApps() -> IslandController {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        h.system.frontmostPID = 88                 // another app, its menus read once
        h.system.send(.appActivated)
        h.system.frontmostPID = 77
        h.system.send(.appActivated)
        return controller
    }

    @Test func aSwitchBackToACachedAppKeepsItsWidthWithNoNotchOnlyFrameBetween() {
        let controller = twoApps()
        let wide = surface.display.mode
        #expect(!wide.isClosed)
        h.system.holdMenuReads = true
        let before = surface.states.count
        h.system.frontmostPID = 88
        h.system.send(.appActivated)
        #expect(surface.states.dropFirst(before).allSatisfy { !$0.mode.isClosed }, "no flicker to the notch")
        h.system.releaseMenuReads()
        #expect(surface.states.dropFirst(before).allSatisfy { !$0.mode.isClosed })
        controller.stop()
    }

    @Test func aSwitchToAnUncachedAppIsNotchOnlyUntilTheReadLands() {
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(!surface.display.mode.isClosed)
        h.system.holdMenuReads = true
        h.system.frontmostPID = 99
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed)
        h.system.releaseMenuReads()
        #expect(!surface.display.mode.isClosed)
        controller.stop()
    }

    @Test func aCachedAppWhoseMenusGrewNarrowsWhenTheReadLands() {
        let controller = twoApps()
        h.system.holdMenuReads = true
        h.system.frontmostPID = 88
        h.system.menuEdge = IslandMenuCoverTests.menus(count: 13)
        h.system.send(.appActivated)
        #expect(!surface.display.mode.isClosed, "provisional until the read lands")
        h.system.releaseMenuReads()
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func aQuitAppAndAFailedReadDropTheCachedTitles() {
        let controller = twoApps()
        h.system.send(.appTerminated(88))
        h.system.holdMenuReads = true
        h.system.frontmostPID = 88
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed, "dropped on quit")
        h.system.holdMenuReads = false
        h.system.releaseMenuReads()
        h.system.menuEdge = nil                      // a failed read drops that app's entry
        h.system.frontmostPID = 77
        h.system.send(.appActivated)                 // provisional from the cache, then the read fails
        #expect(surface.display.mode == .closed, "failed read: nothing cached")
        h.system.menuEdge = IslandMenuCoverTests.menus(count: 4)
        h.system.holdMenuReads = true
        h.system.frontmostPID = 88
        h.system.send(.appActivated)
        h.system.frontmostPID = 77
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed, "nothing cached for it any more")
        controller.stop()
    }

    @Test func theFrontAppsWindowChangesAreWatchedAndTheWatchStopsWithTheIsland() {
        let controller = h.makeController()
        controller.start()
        h.system.send(.appActivated)
        #expect(h.system.watchedPIDs.last == .some(77))
        controller.stop()
        #expect(h.system.watchedPIDs.last == .some(nil))
    }

    // MARK: A slow window list

    private func crowdTheRight() { h.system.addStatusItem(x: 825 + 4, width: 200) }

    @Test func noWindowReadYetCountsAsUnreadSoTheIslandStaysTheNotch() {
        h.system.deferWindowReads(staleList: nil)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        h.system.releaseWindowReads()
        #expect(!surface.display.mode.isClosed, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func anIndicatorOnAStaleListIsNeverCoveredOnceTheReadLands() {
        h.system.deferWindowReads(staleList: h.system.windows)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(!surface.display.mode.isClosed)
        crowdTheRight()                                       // an item came without an event
        #expect(!surface.display.mode.isClosed, "the stale list still stands")
        h.system.releaseWindowReads()
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }

    @Test func aClickOnAStaleListAsksForAReadAndGivesWayWhenItLands() {
        h.system.deferWindowReads(staleList: h.system.windows)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        crowdTheRight()
        let reads = h.system.windowReads
        surface.events.clicked()
        #expect(h.system.windowReads == reads + 1, "the read is asked for before opening")
        #expect(surface.display.mode.isBezel, "opened on the stale list")
        h.system.releaseWindowReads()
        #expect(!surface.display.mode.isBezel, "the bar gives way once the item is known: \(surface.display.mode)")
        controller.stop()
    }

    @Test func hoverOnAStaleListNeverOpensTheBarOnceTheReadLands() {
        h.system.deferWindowReads(staleList: h.system.windows)
        let controller = h.makeController()
        controller.start()
        crowdTheRight()
        surface.events.entered()
        h.system.releaseWindowReads()
        h.scheduler.advance(by: IslandConstants.hoverDwell + 0.05)
        #expect(!surface.display.mode.isBezel, "\(surface.display.mode)")
        controller.stop()
    }

    // MARK: Without Accessibility, opening still works (the lead's decision)

    @Test func withoutAccessibilityHoverAndClickStillOpenTheCardButTheWingsStayTheNotch() {
        h.system.accessibilityTrusted = false
        h.system.addStatusItem(x: 825 + 120)
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(surface.display.mode == .closed, "persistent wings obey never-cover")
        surface.events.entered()
        h.scheduler.advance(by: IslandConstants.hoverDwell + 0.05)
        if case .expanded = surface.display.mode {} else { Issue.record("hover should open the card: \(surface.display.mode)") }
        surface.events.exited()
        h.scheduler.advance(by: IslandConstants.collapseDelay + 0.05)
        #expect(surface.display.mode == .closed, "closes on leave")
        surface.events.clicked()
        if case .expanded = surface.display.mode {} else { Issue.record("click should open the card: \(surface.display.mode)") }
        controller.stop()
    }

    @Test func aGrantWatchesTheFrontAppAgain() {
        h.system.accessibilityTrusted = false
        let controller = h.makeController()
        controller.start()
        let before = h.system.watchedPIDs.count
        h.system.accessibilityTrusted = true
        h.system.send(.accessibilityChanged)
        #expect(h.system.watchedPIDs.count == before + 1)
        #expect(h.system.watchedPIDs.last == .some(77))
        controller.stop()
    }

    @Test func anEmptyMenuReadIsAnEmptyMenuNotAFailure() {
        h.system.menuEdge = IslandMenuTitles(frames: [])
        let controller = h.makeController()
        controller.start()
        h.activities.post(Self.music)
        #expect(!surface.display.mode.isClosed, "no titles: all the room is free, \(surface.display.mode)")
        controller.stop()
    }

    @Test func anUntrustedReadClearsTheWholeCache() {
        let controller = twoApps()
        h.system.accessibilityTrusted = false
        h.system.send(.accessibilityChanged)                 // 77's read comes back untrusted
        #expect(surface.display.mode == .closed)
        h.system.accessibilityTrusted = true
        h.system.holdMenuReads = true
        h.system.frontmostPID = 88                           // cached before, now dropped with the rest
        h.system.send(.appActivated)
        #expect(surface.display.mode == .closed, "\(surface.display.mode)")
        controller.stop()
    }
}
