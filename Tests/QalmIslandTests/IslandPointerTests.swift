import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Pointer rules of 6.2: 100 ms hover intent, 70 ms collapse grace, pin, pin timeout.
@MainActor @Suite struct IslandPointerTests {
    let scheduler = ManualScheduler()

    func pointer(_ expandOn: IslandExpandOn = .hover) -> IslandPointer {
        IslandPointer(scheduler: scheduler, expandOn: expandOn)
    }

    @Test func hoverExpandsAfter100msAndCollapses70msAfterLeaving() {
        let p = pointer()
        var changes: [Bool] = []
        p.onChange = { changes.append($0) }
        p.entered()
        scheduler.advance(by: 0.09)
        #expect(!p.isExpanded)
        scheduler.advance(by: 0.01)
        #expect(p.isExpanded && !p.isPinned)
        p.exited()
        p.entered()                 // back inside before the delay keeps it open
        scheduler.advance(by: 1)
        #expect(p.isExpanded)
        p.exited()
        scheduler.advance(by: 0.06)                 // a tiny grace: grazing the edge does not flicker
        #expect(p.isExpanded)
        scheduler.advance(by: 0.01)                 // then it closes in real time
        #expect(!p.isExpanded)
        #expect(changes == [true, false])
        #expect(p.pendingOneShots == 0)
    }

    @Test func leavingBeforeTheDwellDoesNotExpand() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: 0.05)
        p.exited()
        scheduler.advance(by: 1)
        #expect(!p.isExpanded)
        #expect(scheduler.pending == 0)
    }

    @Test func clickModeIgnoresHover() {
        let p = pointer(.click)
        p.entered()
        scheduler.advance(by: 1)
        #expect(!p.isExpanded)
        p.clicked()
        #expect(p.isExpanded && p.isPinned)
    }

    @Test func pinnedTrayClosesOnSecondClick() {
        let p = pointer()
        p.entered()
        p.clicked()
        #expect(p.isExpanded && p.isPinned)
        p.clicked()
        #expect(!p.isExpanded)
    }

    @Test func pinnedTrayClosesAfterTwentySecondsWithoutThePointer() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.exited()
        scheduler.advance(by: 19)
        #expect(p.isExpanded)
        p.entered()                 // back inside: the timeout restarts on the next exit
        scheduler.advance(by: 5)
        p.exited()
        scheduler.advance(by: 19.9)
        #expect(p.isExpanded)
        scheduler.advance(by: 0.1)
        #expect(!p.isExpanded)
    }

    @Test func pinnedTrayClosesWhenTheFrontmostAppChanges() {
        let p = pointer()
        p.clicked()
        p.appActivated()
        #expect(!p.isExpanded)
        // An unpinned (hover) tray is not affected.
        p.entered()
        scheduler.advance(by: 0.1)
        p.appActivated()
        #expect(p.isExpanded)
    }

    @Test func clickOnHoverExpandedTrayPinsIt() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: 0.1)
        p.clicked()
        #expect(p.isExpanded && p.isPinned)
        p.exited()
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
        p.entered()
        p.autoOpenEnded()
        #expect(p.isExpanded)
        p.exited()
        scheduler.advance(by: 0.4)
        #expect(!p.isExpanded)
    }

    @Test func resetCancelsEverything() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.exited()
        p.reset()
        #expect(!p.isExpanded)
        #expect(scheduler.pending == 0)
    }
}
