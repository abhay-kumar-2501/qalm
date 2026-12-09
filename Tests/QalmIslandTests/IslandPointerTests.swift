import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Pointer rules of 6.2: 180 ms hover intent, 300 ms collapse grace, pin, 3 s pin timeout, Space
/// change and actions close it. A click or the hover dwell opens the bezel bar (`isBezel`); the
/// card (`isExpanded`) opens only from the bar's chevron, or on a click where the bar cannot show
/// (`clickOpensCard`). Hover never opens the card.
@MainActor @Suite struct IslandPointerTests {
    let scheduler = ManualScheduler()

    /// `card`: the display cannot show the bezel bar (no notch, a hidden bar): the card opens instead.
    func pointer(_ expandOn: IslandExpandOn = .hover, card: Bool = false) -> IslandPointer {
        let p = IslandPointer(scheduler: scheduler, expandOn: expandOn)
        p.clickOpensCard = card
        return p
    }

    @Test func hoverOpensTheBarAfter180msAndCloses300msAfterLeaving() {
        #expect(IslandConstants.hoverDwell == 0.18 && IslandConstants.collapseDelay == 0.3)
        let p = pointer()
        var changes: [Bool] = []
        p.onChange = { _ in changes.append(p.isOpen) }
        p.entered()
        scheduler.advance(by: 0.17)                 // passing over on the way to a menu: still closed
        #expect(!p.isOpen)
        scheduler.advance(by: 0.01)
        #expect(p.isBezel && !p.isExpanded && !p.isPinned)
        p.exited()
        p.entered()                 // back inside before the delay keeps it open
        scheduler.advance(by: 1)
        #expect(p.isOpen)
        p.exited()
        scheduler.advance(by: 0.29)                 // grazing the edge does not make it twitch
        #expect(p.isOpen)
        scheduler.advance(by: 0.01)
        #expect(!p.isOpen)
        #expect(changes == [true, false])
        #expect(p.pendingOneShots == 0)
    }

    @Test func leavingBeforeTheDwellDoesNotExpand() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: 0.17)
        p.exited()
        scheduler.advance(by: 1)
        #expect(!p.isOpen)
        #expect(scheduler.pending == 0)
    }

    @Test func clickModeIgnoresHover() {
        let p = pointer(.click)
        p.entered()
        scheduler.advance(by: 1)
        #expect(!p.isOpen)
        p.clicked()
        #expect(p.isOpen && p.isPinned)
    }

    @Test func pinnedTrayClosesOnSecondClick() {
        let p = pointer()
        p.entered()
        p.clicked()
        #expect(p.isOpen && p.isPinned)
        p.clicked()
        #expect(!p.isOpen)
    }

    @Test func pinnedCardClosesThreeSecondsAfterThePointerLeaves() {
        let p = pointer(card: true)
        p.entered()
        p.clicked()
        p.exited()
        scheduler.advance(by: 2.5)
        #expect(p.isOpen)
        p.entered()                 // back inside: the timeout restarts on the next exit
        scheduler.advance(by: 5)
        #expect(p.isOpen)
        p.exited()
        scheduler.advance(by: 2.9)
        #expect(p.isOpen)
        scheduler.advance(by: 0.1)
        #expect(!p.isOpen)
        #expect(!p.isExpanded)
        #expect(scheduler.requested.contains(IslandConstants.pinTimeout))
        #expect(IslandConstants.pinTimeout == 3)
    }

    @Test func aSpaceChangeClosesItWhateverOpenedIt() {
        let p = pointer()
        p.clicked()
        p.spaceChanged()
        #expect(!p.isOpen && !p.isPinned)
        p.entered()
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(p.isOpen)
        p.spaceChanged()
        #expect(!p.isOpen)
        #expect(scheduler.pending == 0)
    }

    @Test func runningAnActionClosesIt() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.actionRan()
        #expect(!p.isOpen && !p.isPinned)
        #expect(scheduler.pending == 0)
    }

    @Test func pinnedTrayClosesWhenTheFrontmostAppChanges() {
        let p = pointer()
        p.clicked()
        p.appActivated()
        #expect(!p.isOpen)
        // An unpinned (hover) tray is not affected.
        p.entered()
        scheduler.advance(by: IslandConstants.hoverDwell)
        p.appActivated()
        #expect(p.isOpen)
    }

    @Test func clickOnHoverExpandedTrayPinsIt() {
        let p = pointer()
        p.entered()
        scheduler.advance(by: IslandConstants.hoverDwell)
        p.clicked()
        #expect(p.isOpen && p.isPinned)
        p.exited()
        scheduler.advance(by: 1)
        #expect(p.isOpen)
    }

    @Test func hoverOpensTheBarByDefault() {
        #expect(SettingKey<IslandExpandOn>.islandExpandOn.defaultValue == .hover)
    }

    @Test func hoverNeverOpensTheCard() {
        let p = pointer(.hover)
        p.entered()
        scheduler.advance(by: 5)
        #expect(p.isBezel && !p.isExpanded)     // the bar, never the card
        p.moved()
        scheduler.advance(by: 5)
        #expect(!p.isExpanded)
        // Where the bar cannot show, hover opens nothing (a click still opens the card).
        let q = pointer(.hover, card: true)
        q.entered()
        q.moved()
        scheduler.advance(by: 5)
        #expect(!q.isOpen && q.isHovering && q.pendingOneShots == 0)
        q.clicked()
        #expect(q.isExpanded && q.isPinned)
        // The bar going away mid-dwell (full screen) opens nothing either.
        let r = pointer(.hover)
        r.entered()
        r.clickOpensCard = true
        scheduler.advance(by: 1)
        #expect(!r.isOpen)
    }

    @Test func aPointerSlidingAcrossDoesNotOpenItAndSettlingDoes() {
        let p = pointer(.hover)
        p.entered()
        for _ in 0..<10 {                       // sliding along the top edge, across the notch
            scheduler.advance(by: 0.1)
            p.moved()
        }
        #expect(!p.isOpen)
        scheduler.advance(by: IslandConstants.hoverDwell - 0.01)
        #expect(!p.isOpen)
        scheduler.advance(by: 0.01)             // resting `hoverDwell` after the last move
        #expect(p.isBezel)
        #expect(p.pendingOneShots == 0)
    }

    // `moved(to:)` judges real movement from an anchor in screen points (2 pt, |dx| + |dy|), not
    // per event: jitter never counts, a slow drift or slide adds up.
    private let rest = CGPoint(x: 735, y: 945)
    private let step = IslandConstants.hoverDwell / 6

    @Test func jitterOfOnePointAroundARestingPointerOpensAtTheDwell() {
        let p = pointer(.hover)
        p.entered()
        let offsets: [CGFloat] = [0, 1, -1, 0.5, -0.5, 1]
        for (i, dx) in offsets.enumerated() {
            if i > 0 { scheduler.advance(by: step) }
            p.moved(to: CGPoint(x: rest.x + dx, y: rest.y + (i.isMultiple(of: 2) ? 0 : 0.5)))
        }
        #expect(!p.isOpen)
        scheduler.advance(by: IslandConstants.hoverDwell - step * 5 + 0.001)
        #expect(p.isBezel)                      // `hoverDwell` after entry: the jitter restarted nothing
    }

    @Test func aSlowDriftAfterTheShapeGrewStartsTheDwell() {
        let p = pointer(.hover)
        p.entered(intent: false)                // the wings grew under the pointer
        for i in 0..<4 {                        // drifting 1 pt per event
            p.moved(to: CGPoint(x: rest.x + CGFloat(i), y: rest.y))
            scheduler.advance(by: 0.01)
        }
        #expect(p.pendingOneShots == 1)         // 2 pt from the anchor: the dwell started
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(p.isBezel)
    }

    @Test func aSteadySlowSlideDoesNotOpenWhileSliding() {
        let p = pointer(.hover)
        p.entered()
        for i in 0..<40 {                       // 1.5 pt per event, along the top edge
            scheduler.advance(by: IslandConstants.hoverDwell / 4)
            p.moved(to: CGPoint(x: rest.x + CGFloat(i) * 1.5, y: rest.y))
            #expect(!p.isOpen)
        }
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(p.isBezel)                      // it settled: now it opens
    }

    @Test func thePanelResizingUnderAStillPointerIsNoMove() {
        let p = pointer(.hover)
        p.entered()
        p.moved(to: rest)
        scheduler.advance(by: IslandConstants.hoverDwell - 0.02)
        // The panel resized (the shape grew or shrank); the pointer's screen point is unchanged.
        p.moved(to: rest)
        p.moved(to: rest)
        scheduler.advance(by: 0.02)
        #expect(p.isBezel)                      // no move forwarded: the dwell from entry held
        // A settle (the shape grew under it) re-anchors; the same screen point is still no move.
        let q = pointer(.hover)
        q.entered(intent: false)
        q.moved(to: rest)
        q.moved(to: rest)
        scheduler.advance(by: 1)
        #expect(!q.isOpen && q.pendingOneShots == 0)
    }

    @Test func whereHoverMayNotOpenOnlyAClickDoes() {
        let p = pointer(.hover)
        p.hoverMayOpen = false                  // crowded or unread menus, a menu being tracked
        p.entered()
        p.moved()
        scheduler.advance(by: 5)
        #expect(!p.isOpen && p.isHovering && p.pendingOneShots == 0)
        p.clicked()
        #expect(p.isBezel && p.isPinned)
        // Turning false mid-dwell cancels it.
        let q = pointer(.hover)
        q.entered()
        q.hoverMayOpen = false
        #expect(q.pendingOneShots == 0)
        scheduler.advance(by: 1)
        #expect(!q.isOpen)
        q.hoverMayOpen = true
        q.moved()
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(q.isBezel)
    }

    @Test func clickModeOpensOnClickOnlyAndHoverIsJustAnAffordance() {
        let p = pointer(.click)
        var hovers: [Bool] = []
        p.onHoverChange = { hovers.append($0) }
        p.entered()
        p.moved()
        scheduler.advance(by: 5)
        #expect(!p.isOpen && p.isHovering)
        p.clicked()
        #expect(p.isOpen && p.isPinned && !p.isHovering)
        p.clicked()
        #expect(!p.isOpen && p.isHovering)
        p.exited()
        #expect(!p.isHovering)
        #expect(hovers == [true, false, true, false])
    }

    @Test func wingsGrowingUnderARestingPointerNeverOpenIt() {
        let p = pointer(.hover)
        p.entered(intent: false)                // the shape grew under a pointer that did not move
        scheduler.advance(by: 5)
        #expect(!p.isOpen && p.isHovering)
        #expect(p.pendingOneShots == 0)
        p.moved()                               // the pointer really moves: now it is intent
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(p.isOpen)
    }

    @Test func closingWithThePointerStillOnTheShapeDoesNotReopenOnHover() {
        let p = pointer(.hover)
        p.entered()
        p.clicked()
        #expect(p.isOpen)
        p.clicked()
        #expect(!p.isOpen)
        p.moved()
        scheduler.advance(by: 1)
        #expect(!p.isOpen)                  // stays closed until the pointer leaves
        p.exited()
        p.entered()
        scheduler.advance(by: IslandConstants.hoverDwell)
        #expect(p.isOpen)                   // a new entry dwells again
    }

    @Test func movingBeforeTheShapeSettlesUnderItDoesNothing() {
        let p = pointer(.hover)
        p.moved()                               // not inside: no dwell
        scheduler.advance(by: 1)
        #expect(!p.isOpen && p.pendingOneShots == 0)
    }

    @Test func resetCancelsEverything() {
        let p = pointer()
        p.entered()
        p.clicked()
        p.exited()
        p.reset()
        #expect(!p.isOpen)
        #expect(scheduler.pending == 0)
    }

    @Test func aClickedBarClosesOnASecondClickOrThreeSecondsAfterThePointerLeft() {
        let p = pointer(.click)
        p.clicked()
        #expect(p.isBezel && p.isPinned && !p.isExpanded)
        p.clicked()
        #expect(!p.isOpen)
        p.entered()
        p.clicked()
        p.exited()
        scheduler.advance(by: 2.9)
        #expect(p.isBezel)
        p.entered()                             // back inside: the timeout restarts on the next exit
        scheduler.advance(by: 5)
        #expect(p.isBezel)
        p.exited()
        scheduler.advance(by: IslandConstants.pinTimeout)
        #expect(!p.isOpen)
        #expect(p.pendingOneShots == 0)
    }

    @Test func theChevronOpensTheCardAndEscClosesEverything() {
        let p = pointer(.click)
        p.clicked()
        p.openDetails()
        #expect(p.isExpanded && !p.isBezel && p.isPinned)
        p.escape()
        #expect(!p.isOpen)
        p.clicked()
        p.escape()
        #expect(!p.isOpen)
    }

    @Test func whereTheBarCannotShowAClickOpensTheCardAndAHeldBarIsLetGo() {
        let p = pointer(.click, card: true)
        p.clicked()
        #expect(p.isExpanded && !p.isBezel)
        p.clicked()
        let q = pointer(.click)
        q.clicked()
        #expect(q.isBezel)
        var told = 0
        q.onChange = { _ in told += 1 }
        q.clickOpensCard = true                 // full screen, an auto-hidden bar: the bar goes quietly
        #expect(!q.isOpen && told == 0)
    }
}
