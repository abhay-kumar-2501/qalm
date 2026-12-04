import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@Suite struct ReadoutVisibilityTests {
    // The notch measured on the target Mac (x 646 to 825).
    private let notch = NotchInfo(rect: CGRect(x: 646, y: 924, width: 179, height: 32),
                                  leftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                  rightArea: CGRect(x: 825, y: 924, width: 645, height: 32),
                                  menuBarHeight: 32)

    private func state(_ frame: CGRect, exists: Bool = true, occluded: Bool = false, notch: NotchInfo? = nil,
                       menuBarScreen: CGRect? = nil, barHidden: Bool = false) -> ReadoutVisibility.State {
        ReadoutVisibility.state(windowExists: exists, occlusionVisible: !occluded, frame: frame, notch: notch,
                                menuBarScreen: menuBarScreen, menuBarHidden: barHidden)
    }

    @Test func fittingItemIsVisible() {
        // Day-1 reading: frame (867, 923, 205, 33), occlusion .visible.
        #expect(state(CGRect(x: 867, y: 923, width: 205, height: 33), notch: notch) == .visible)
    }

    @Test func tooWideItemIsCrowded() {
        // Day-1 reading: frame (-715, 923, 1716, 33), occlusion without .visible.
        #expect(state(CGRect(x: -715, y: 923, width: 1716, height: 33), occluded: true, notch: notch) == .crowded)
    }

    /// Round 2 A1: a hidden menu bar (full screen) occludes the item but leaves it in place. That
    /// is not crowding; before, it read as "hidden" and stepped the ladder down.
    @Test func anOccludedItemInPlaceIsAHiddenBarNotCrowding() {
        let right = CGRect(x: 900, y: 923, width: 100, height: 33)
        #expect(state(right, occluded: true, notch: notch) == .barHidden)
        #expect(state(right, notch: notch, barHidden: true) == .barHidden)             // the shared signal
        #expect(state(CGRect(x: 10, y: 923, width: 100, height: 33), occluded: true, notch: nil) == .barHidden)
    }

    @Test func onlyADisplacedFrameOrNoWindowIsCrowding() {
        let right = CGRect(x: 900, y: 923, width: 100, height: 33)
        #expect(state(right, exists: false, notch: notch) == .crowded)
        #expect(state(CGRect(x: 700, y: 923, width: 100, height: 33), notch: notch) == .crowded)   // under the notch
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(state(CGRect(x: -400, y: 1055, width: 500, height: 25), menuBarScreen: screen) == .crowded)   // off the display
        #expect(state(CGRect(x: 1500, y: 1055, width: 100, height: 25), menuBarScreen: screen) == .visible)
    }

    /// Review finding 4: the displaced-frame test runs first, against the menu bar's display. With
    /// the bar set to hide always, every reading is occluded, and before this a crowded-out item
    /// read as a hidden bar, so the ladder froze and never stepped down.
    @Test func crowdingIsSeenEvenWhileTheBarAutoHides() {
        let builtIn = CGRect(x: 0, y: 0, width: 1470, height: 956)
        #expect(state(CGRect(x: -715, y: 923, width: 1716, height: 33), occluded: true, notch: notch,
                      menuBarScreen: builtIn, barHidden: true) == .crowded)
        #expect(state(CGRect(x: 900, y: 923, width: 100, height: 33), occluded: true, notch: notch,
                      menuBarScreen: builtIn, barHidden: true) == .barHidden)
    }

    /// An external display to the left: an item macOS pushed onto it is crowded out of the
    /// built-in menu bar, even though it sits on a screen and is not occluded.
    @Test func anItemOnAnotherDisplayIsCrowded() {
        let builtIn = CGRect(x: 0, y: 0, width: 1470, height: 956)
        #expect(state(CGRect(x: -300, y: 1055, width: 120, height: 25), notch: notch, menuBarScreen: builtIn) == .crowded)
    }

    /// B1: the item is judged against the menu bar it is on. With an external display that has
    /// its own menu bar (separate Spaces), an item on that bar is visible, not crowded off the
    /// built-in one; the external display's own hidden-bar signal counts, not the built-in's.
    @Test func anItemOnTheExternalDisplaysMenuBarIsVisible() {
        let builtIn = ReadoutVisibility.Screen(frame: CGRect(x: 0, y: 0, width: 1470, height: 956), notch: notch)
        let external = ReadoutVisibility.Screen(frame: CGRect(x: 1470, y: 0, width: 1920, height: 1080), notch: nil)
        let onExternal = CGRect(x: 2800, y: 1055, width: 100, height: 25)
        var asked: [CGRect] = []
        let hidden: (CGRect) -> Bool = { asked.append($0); return false }
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: true, frame: onExternal,
                                        screens: [builtIn, external], menuBarHidden: hidden) == .visible)
        #expect(asked == [external.frame])                       // that display's bar, not the built-in's
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: false, frame: onExternal,
                                        screens: [builtIn, external], menuBarHidden: { $0 == external.frame }) == .barHidden)
        // The same item when only the built-in display has a menu bar: on no menu bar, crowded.
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: true, frame: onExternal,
                                        screens: [builtIn], menuBarHidden: { _ in false }) == .crowded)
        // Crowded out of the built-in bar (macOS moved it far left) or under its notch: crowded.
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: false,
                                        frame: CGRect(x: -715, y: 923, width: 1716, height: 33),
                                        screens: [builtIn, external], menuBarHidden: { _ in false }) == .crowded)
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: true,
                                        frame: CGRect(x: 700, y: 923, width: 100, height: 33),
                                        screens: [builtIn, external], menuBarHidden: { _ in false }) == .crowded)
        #expect(ReadoutVisibility.state(windowExists: true, occlusionVisible: true,
                                        frame: CGRect(x: 900, y: 923, width: 100, height: 33),
                                        screens: [builtIn, external], menuBarHidden: { _ in false }) == .visible)
        #expect(ReadoutVisibility.state(windowExists: false, occlusionVisible: true, frame: onExternal,
                                        screens: [builtIn, external], menuBarHidden: { _ in false }) == .crowded)
    }

    @Test func notchEdgeIsInclusiveOfTheRightEdge() {
        #expect(state(CGRect(x: 825, y: 923, width: 100, height: 33), notch: notch) == .visible)
        #expect(state(CGRect(x: 824.5, y: 923, width: 100, height: 33), notch: notch) == .crowded)
    }
}

@Suite struct ReadoutLadderTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    /// `#expect` cannot call a mutating method directly.
    private func step(_ ladder: inout ReadoutLadder, hidden: Bool, _ now: Date) -> Bool {
        ladder.observe(hidden: hidden, now: now)
    }

    @Test func levelsForThreeFields() {
        #expect(ReadoutLadder.levels(fieldCount: 3) == [.full, .compact, .dropped(1), .dropped(2), .glyph, .island])
        #expect(ReadoutLadder.levels(fieldCount: 1) == [.full, .compact, .glyph, .island])
        #expect(ReadoutLadder.levels(fieldCount: 4).count == 7)
        #expect(ReadoutLadder.levels(fieldCount: 0) == [.full, .compact, .glyph, .island])
    }

    @Test func startsFullAndStaysWhileVisible() {
        var ladder = ReadoutLadder(fieldCount: 3)
        #expect(ladder.level == .full)
        #expect(!step(&ladder, hidden: false, at(0)))
        #expect(!step(&ladder, hidden: false, at(100)))
        #expect(ladder.level == .full)
        #expect(ladder.nextStepUp == nil)
    }

    @Test func eachHiddenObservationStepsDownOneLevel() {
        var ladder = ReadoutLadder(fieldCount: 3)
        var seen: [ReadoutLadder.Level] = []
        for i in 0..<5 {
            #expect(step(&ladder, hidden: true, at(Double(i))))
            seen.append(ladder.level)
        }
        #expect(seen == [.compact, .dropped(1), .dropped(2), .glyph, .island])
        #expect(ladder.isAtBottom)
    }

    @Test func atTheBottomHiddenChangesNothing() {
        var ladder = ReadoutLadder(fieldCount: 2)
        for i in 0..<4 { ladder.observe(hidden: true, now: at(Double(i))) }
        #expect(ladder.level == .island)
        #expect(!step(&ladder, hidden: true, at(10)))
        #expect(ladder.level == .island)
    }

    @Test func visibleStepsUpOnlyAfterTheHold() {
        var ladder = ReadoutLadder(fieldCount: 3)
        ladder.observe(hidden: true, now: at(0))            // compact
        ladder.observe(hidden: true, now: at(1))            // dropped(1), hold starts at 1
        #expect(!step(&ladder, hidden: false, at(2)))
        #expect(!step(&ladder, hidden: false, at(10.9)))
        #expect(ladder.level == .dropped(1))
        #expect(ladder.nextStepUp == at(11))
        #expect(step(&ladder, hidden: false, at(11)))
        #expect(ladder.level == .compact)
    }

    @Test func eachStepUpNeedsItsOwnHold() {
        var ladder = ReadoutLadder(fieldCount: 3)
        ladder.observe(hidden: true, now: at(0))            // compact
        ladder.observe(hidden: true, now: at(1))            // dropped(1)
        #expect(step(&ladder, hidden: false, at(11))) // compact
        #expect(!step(&ladder, hidden: false, at(12)))
        #expect(!step(&ladder, hidden: false, at(20.9)))
        #expect(ladder.level == .compact)
        #expect(step(&ladder, hidden: false, at(21))) // full
        #expect(ladder.level == .full)
        #expect(!step(&ladder, hidden: false, at(100)))
    }

    @Test func aHiddenObservationRestartsTheHold() {
        var ladder = ReadoutLadder(fieldCount: 3)
        ladder.observe(hidden: true, now: at(0))            // compact
        ladder.observe(hidden: true, now: at(1))            // dropped(1)
        #expect(!step(&ladder, hidden: false, at(9)))
        ladder.observe(hidden: true, now: at(10))           // dropped(2), hold restarts at 10
        #expect(!step(&ladder, hidden: false, at(15)))
        #expect(!step(&ladder, hidden: false, at(19.9)))
        #expect(ladder.level == .dropped(2))
        #expect(step(&ladder, hidden: false, at(20)))
        #expect(ladder.level == .dropped(1))
    }

    @Test func doesNotOscillateWhenSteppingUpMakesItHiddenAgain() {
        var ladder = ReadoutLadder(fieldCount: 2)
        ladder.observe(hidden: true, now: at(0))            // compact
        ladder.observe(hidden: true, now: at(1))            // dropped(1)
        #expect(step(&ladder, hidden: false, at(11))) // up to compact
        #expect(ladder.level == .compact)
        // The wider string does not fit: hidden again, straight back down.
        #expect(step(&ladder, hidden: true, at(12)))
        #expect(ladder.level == .dropped(1))
        // The hold restarted at 12, so a visible reading at 21 is too early.
        #expect(!step(&ladder, hidden: false, at(21)))
        #expect(ladder.level == .dropped(1))
        #expect(step(&ladder, hidden: false, at(22)))
        #expect(ladder.level == .compact)
        // Over a minute of flapping, steps up are at least 10 s apart.
        var upTimes: [TimeInterval] = []
        var time: TimeInterval = 22
        for _ in 0..<60 {
            time += 1
            let before = ladder.level
            // Hidden whenever the level is above dropped(1), as if compact never fits.
            let hidden = before == .compact
            if ladder.observe(hidden: hidden, now: at(time)), !hidden { upTimes.append(time) }
        }
        for pair in zip(upTimes, upTimes.dropFirst()) { #expect(pair.1 - pair.0 >= 10) }
    }

    @Test func climbsAllTheWayFromTheIslandOneStepPerHold() {
        var ladder = ReadoutLadder(fieldCount: 2)
        for i in 0..<4 { ladder.observe(hidden: true, now: at(Double(i))) }   // island, hold from 3
        var levels: [ReadoutLadder.Level] = []
        var time: TimeInterval = 3
        while ladder.level != .full, time < 200 {
            time += 1
            if ladder.observe(hidden: false, now: at(time)) { levels.append(ladder.level) }
        }
        #expect(levels == [.glyph, .dropped(1), .compact, .full])
        #expect(time == 3 + 40)
    }

    /// Round 2 A1, A2: while the menu bar is hidden the ladder holds still, and the steps a
    /// hiding bar caused just before the freeze are undone at once, not one per 10 s.
    @Test func aHiddenBarFreezesTheLadderAndRestoresTheLevelDirectly() {
        var ladder = ReadoutLadder(fieldCount: 3)
        // Entering full screen: two misread checks step it down before the bar is seen hidden.
        ladder.observe(hidden: true, now: at(0))            // compact
        ladder.observe(hidden: true, now: at(1))            // dropped(1)
        let restored = ladder.freeze(now: at(2))
        #expect(restored)                                   // straight back to full
        #expect(ladder.level == .full)
        #expect(ladder.isFrozen)
        // Frozen: nothing steps it, and nothing is waiting.
        #expect(!step(&ladder, hidden: true, at(3)))
        #expect(!step(&ladder, hidden: true, at(4)))
        #expect(ladder.level == .full)
        #expect(ladder.nextStepUp == nil)
        // The bar shows again: the level is the one from before, immediately.
        ladder.thaw(now: at(600))
        #expect(!ladder.isFrozen)
        #expect(ladder.level == .full)
        // Real crowding afterwards still steps down as usual.
        #expect(step(&ladder, hidden: true, at(601)))
        #expect(ladder.level == .compact)
    }

    @Test func realCrowdingLongBeforeTheBarHidIsKept() {
        var ladder = ReadoutLadder(fieldCount: 2)
        for i in 0..<4 { ladder.observe(hidden: true, now: at(Double(i))) }   // island
        let undone = ladder.freeze(now: at(60))
        #expect(!undone)                                    // a minute later: genuine crowding stays
        #expect(ladder.level == .island)
        ladder.thaw(now: at(120))
        #expect(ladder.level == .island)
        #expect(ladder.nextStepUp == at(130))               // climbing waits a hold from the return
    }

    @Test func resetReturnsToFullForTheNewFieldCount() {
        var ladder = ReadoutLadder(fieldCount: 3)
        ladder.observe(hidden: true, now: at(0))
        ladder.observe(hidden: true, now: at(1))
        ladder.reset(fieldCount: 1)
        #expect(ladder.level == .full)
        #expect(ladder.fieldCount == 1)
        #expect(ladder.nextStepUp == nil)
        #expect(ladder.levels == [.full, .compact, .glyph, .island])
    }

    @Test func visibleFieldCountFollowsTheDroppedLevels() {
        var ladder = ReadoutLadder(fieldCount: 4)
        #expect(ladder.visibleFieldCount == 4)
        ladder.observe(hidden: true, now: at(0))
        #expect(ladder.visibleFieldCount == 4)              // compact
        ladder.observe(hidden: true, now: at(1))
        #expect(ladder.visibleFieldCount == 3)
        ladder.observe(hidden: true, now: at(2))
        ladder.observe(hidden: true, now: at(3))
        #expect(ladder.level == .dropped(3))
        #expect(ladder.visibleFieldCount == 1)
    }
}

/// Round 2 A3: the "Menu bar full" notice has a way to act and a way to close it.
@MainActor @Suite struct ReadoutFullNoticeTests {
    @Test func menuBarFullOffersChooseFieldsAndOK() {
        let chosen = ChoiceCounter()
        let notice = MenuBarReadoutController.fullNotice { chosen.count += 1 }
        #expect(notice.id == "readout.full")
        #expect(notice.title == "Menu bar full")
        #expect(notice.actions.map(\.title) == ["Choose Fields…", "OK"])
        #expect(notice.actions.first?.role == .primary)
        #expect(notice.actions.last?.role == .cancel)
        notice.actions.first?.run()
        #expect(chosen.count == 1)
    }
}

@MainActor private final class ChoiceCounter {
    var count = 0
}
