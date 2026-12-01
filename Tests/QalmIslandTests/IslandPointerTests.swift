import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Pointer rules of 6.2: hover dwell, collapse delay, pin, pin timeout.
@MainActor @Suite struct IslandPointerTests {
    let scheduler = ManualScheduler()

    func pointer(_ expandOn: IslandExpandOn = .hover) -> IslandPointer {
        IslandPointer(scheduler: scheduler, expandOn: expandOn)
    }

    @Test func hoverExpandsAfter150msAndCollapses400msAfterLeaving() {
        let p = pointer()
        var changes: [Bool] = []
        p.onChange = { changes.append($0) }
        p.entered(.core)
        scheduler.advance(by: 0.1)
        #expect(!p.isExpanded)
        scheduler.advance(by: 0.05)
        #expect(p.isExpanded && !p.isPinned)
        p.exited(.core)
        p.entered(.tray)                 // moving down into the tray keeps it open
        scheduler.advance(by: 1)
        #expect(p.isExpanded)
        p.exited(.tray)
        scheduler.advance(by: 0.39)
        #expect(p.isExpanded)
        scheduler.advance(by: 0.01)
        #expect(!p.isExpanded)
        #expect(changes == [true, false])
        #expect(p.pendingOneShots == 0)
    }

    @Test func leavingBeforeTheDwellDoesNotExpand() {
        let p = pointer()
        p.entered(.core)
        scheduler.advance(by: 0.1)
        p.exited(.core)
        scheduler.advance(by: 1)
        #expect(!p.isExpanded)
        #expect(scheduler.pending == 0)
    }

    @Test func clickModeIgnoresHover() {
        let p = pointer(.click)
        p.entered(.core)
        scheduler.advance(by: 1)
        #expect(!p.isExpanded)
        p.clickedCore()
        #expect(p.isExpanded && p.isPinned)
    }

    @Test func pinnedTrayClosesOnSecondClick() {
        let p = pointer()
        p.entered(.core)
        p.clickedCore()
        #expect(p.isExpanded && p.isPinned)
        p.clickedCore()
        #expect(!p.isExpanded)
    }

    @Test func pinnedTrayClosesAfterTwentySecondsWithoutThePointer() {
        let p = pointer()
        p.entered(.core)
        p.clickedCore()
        p.exited(.core)
        scheduler.advance(by: 19)
        #expect(p.isExpanded)
        p.entered(.tray)                 // back inside: the timeout restarts on the next exit
        scheduler.advance(by: 5)
        p.exited(.tray)
        scheduler.advance(by: 19.9)
        #expect(p.isExpanded)
        scheduler.advance(by: 0.1)
        #expect(!p.isExpanded)
    }

    @Test func pinnedTrayClosesWhenTheFrontmostAppChanges() {
        let p = pointer()
        p.clickedCore()
        p.appActivated()
        #expect(!p.isExpanded)
        // An unpinned (hover) tray is not affected.
        p.entered(.core)
        scheduler.advance(by: 0.15)
        p.appActivated()
        #expect(p.isExpanded)
    }

    @Test func clickOnHoverExpandedTrayPinsIt() {
        let p = pointer()
        p.entered(.core)
        scheduler.advance(by: 0.15)
        p.clickedCore()
        #expect(p.isExpanded && p.isPinned)
        p.exited(.core)
        scheduler.advance(by: 1)
        #expect(p.isExpanded)
    }

    @Test func autoOpenedTrayClosesWhenItsNoticeEndsUnlessThePointerIsIn() {
        let p = pointer()
        p.autoOpen()
        #expect(p.isExpanded && p.isAutoOpened)
        scheduler.advance(by: 5)
        #expect(p.isExpanded)
        p.autoOpenEnded()
        #expect(!p.isExpanded)

        p.autoOpen()
        p.entered(.tray)
        p.autoOpenEnded()
        #expect(p.isExpanded)
        p.exited(.tray)
        scheduler.advance(by: 0.4)
        #expect(!p.isExpanded)
    }

    @Test func resetCancelsEverything() {
        let p = pointer()
        p.entered(.core)
        p.clickedCore()
        p.exited(.core)
        p.reset()
        #expect(!p.isExpanded)
        #expect(scheduler.pending == 0)
    }
}
