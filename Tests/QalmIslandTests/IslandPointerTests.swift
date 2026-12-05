import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Pointer rules of 6.2 with the round-2 timings (B6, B10, B11): 250 ms hover intent, 350 ms
/// collapse grace, pin, 3 s pin timeout, Space change and actions close it.
@MainActor @Suite struct IslandPointerTests {
    let scheduler = ManualScheduler()

    func pointer(_ expandOn: IslandExpandOn = .hover) -> IslandPointer {
        IslandPointer(scheduler: scheduler, expandOn: expandOn)
    }

    @Test func hoverExpandsAfter250msAndCollapses350msAfterLeaving() {
        let p = pointer()
        var changes: [Bool] = []
        p.onChange = { changes.append($0) }
        p.entered()
        scheduler.advance(by: 0.2)                  // passing over on the way to a menu: still closed
        #expect(!p.isExpanded)
        scheduler.advance(by: 0.05)
        #expect(p.isExpanded && !p.isPinned)
        p.exited()
        p.entered()                 // back inside before the delay keeps it open
        scheduler.advance(by: 1)
        #expect(p.isExpanded)
        p.exited()
        scheduler.advance(by: 0.3)                  // grazing the edge does not make it twitch
        #expect(p.isExpanded)
        scheduler.advance(by: 0.05)
        #expect(!p.isExpanded)
        #expect(changes == [true, false])
        #expect(p.pendingOneShots == 0)
    }

    @Test func leavingBeforeTheDwellDoesNotExpand() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: 0.2)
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

    @Test func pinnedTrayClosesThreeSecondsAfterThePointerLeaves() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.exited()
        scheduler.advance(by: 2.5)
        #expect(p.isExpanded)
        p.entered()                 // back inside: the timeout restarts on the next exit
        scheduler.advance(by: 5)
        #expect(p.isExpanded)
        p.exited()
        scheduler.advance(by: 2.9)
        #expect(p.isExpanded)
        scheduler.advance(by: 0.1)
        #expect(!p.isExpanded)
        #expect(scheduler.requested.contains(IslandConstants.pinTimeout))
        #expect(IslandConstants.pinTimeout == 3)
    }

    @Test func aSpaceChangeClosesItWhateverOpenedIt() {
        let p = pointer()
        p.clicked()
        p.spaceChanged()
        #expect(!p.isExpanded && !p.isPinned)
        p.entered()
        scheduler.advance(by: 0.25)
        #expect(p.isExpanded)
        p.spaceChanged()
        #expect(!p.isExpanded)
        #expect(scheduler.pending == 0)
    }

    @Test func runningAnActionClosesIt() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.actionRan()
        #expect(!p.isExpanded && !p.isPinned)
        #expect(scheduler.pending == 0)
    }

    @Test func pinnedTrayClosesWhenTheFrontmostAppChanges() {
        let p = pointer()
        p.clicked()
        p.appActivated()
        #expect(!p.isExpanded)
        // An unpinned (hover) tray is not affected.
        p.entered()
        scheduler.advance(by: 0.25)
        p.appActivated()
        #expect(p.isExpanded)
    }

    @Test func clickOnHoverExpandedTrayPinsIt() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: 0.25)
        p.clicked()
        #expect(p.isExpanded && p.isPinned)
        p.exited()
        scheduler.advance(by: 1)
        #expect(p.isExpanded)
    }

    @Test func theDefaultOpensOnClickOnlyAndHoverIsJustAnAffordance() {
        #expect(SettingKey<IslandExpandOn>.islandExpandOn.defaultValue == .click)
        let p = pointer(.click)
        var hovers: [Bool] = []
        p.onHoverChange = { hovers.append($0) }
        p.entered()
        p.moved()
        scheduler.advance(by: 5)
        #expect(!p.isExpanded && p.isHovering)
        p.clicked()
        #expect(p.isExpanded && p.isPinned && !p.isHovering)
        p.clicked()
        #expect(!p.isExpanded && p.isHovering)
        p.exited()
        #expect(!p.isHovering)
        #expect(hovers == [true, false, true, false])
    }

    @Test func wingsGrowingUnderARestingPointerNeverOpenIt() {
        let p = pointer(.hover)
        p.entered(intent: false)                // the shape grew under a pointer that did not move
        scheduler.advance(by: 5)
        #expect(!p.isExpanded && p.isHovering)
        #expect(p.pendingOneShots == 0)
        p.moved()                               // the pointer really moves: now it is intent
        scheduler.advance(by: 0.25)
        #expect(p.isExpanded)
    }

    @Test func closingWithThePointerStillOnTheShapeDoesNotReopenOnHover() {
        let p = pointer(.hover)
        p.entered()
        p.clicked()
        #expect(p.isExpanded)
        p.clicked()
        #expect(!p.isExpanded)
        p.moved()
        scheduler.advance(by: 1)
        #expect(!p.isExpanded)                  // stays closed until the pointer leaves
        p.exited()
        p.entered()
        scheduler.advance(by: 0.25)
        #expect(p.isExpanded)                   // a new entry dwells again
    }

    @Test func movingBeforeTheShapeSettlesUnderItDoesNothing() {
        let p = pointer(.hover)
        p.moved()                               // not inside: no dwell
        scheduler.advance(by: 1)
        #expect(!p.isExpanded && p.pendingOneShots == 0)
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
