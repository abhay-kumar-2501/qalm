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

    @Test func fittingItemIsVisible() {
        // Day-1 reading: frame (867, 923, 205, 33), occlusion .visible.
        #expect(!ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: true,
                                            frame: CGRect(x: 867, y: 923, width: 205, height: 33), notch: notch))
    }

    @Test func tooWideItemIsHidden() {
        // Day-1 reading: frame (-715, 923, 1716, 33), occlusion without .visible.
        #expect(ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: false,
                                           frame: CGRect(x: -715, y: 923, width: 1716, height: 33), notch: notch))
    }

    @Test func eachSignalAloneHidesTheItem() {
        let right = CGRect(x: 900, y: 923, width: 100, height: 33)
        #expect(ReadoutVisibility.isHidden(windowExists: false, occlusionVisible: true, frame: right, notch: notch))
        #expect(ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: false, frame: right, notch: notch))
        #expect(ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: true,
                                           frame: CGRect(x: 700, y: 923, width: 100, height: 33), notch: notch))
    }

    @Test func notchEdgeIsInclusiveOfTheRightEdge() {
        #expect(!ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: true,
                                            frame: CGRect(x: 825, y: 923, width: 100, height: 33), notch: notch))
        #expect(ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: true,
                                           frame: CGRect(x: 824.5, y: 923, width: 100, height: 33), notch: notch))
    }

    @Test func withoutANotchOnlyWindowAndOcclusionCount() {
        let left = CGRect(x: 10, y: 923, width: 100, height: 33)
        #expect(!ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: true, frame: left, notch: nil))
        #expect(ReadoutVisibility.isHidden(windowExists: true, occlusionVisible: false, frame: left, notch: nil))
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
