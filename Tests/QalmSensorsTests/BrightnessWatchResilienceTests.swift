import Foundation
import Testing
@testable import QalmSensors

/// Finding 8 (Sensors part) and the brightness watch's latched gates.
@Suite struct BrightnessWatchResilienceTests {
    /// A panel without a luminance reading is not searched for on every tick: 2 s, 4 s, ...
    /// up to a minute between searches, and at once again after a hit.
    @Test func aMissingFramebufferIsSearchedForLessAndLessOften() {
        var rescan = FramebufferRescan()
        #expect(rescan.allows(at: 0))
        rescan.missed(at: 0)
        #expect(!rescan.allows(at: 1))          // the next ticks read nothing at all
        #expect(rescan.allows(at: FramebufferRescan.first))
        rescan.missed(at: 2)
        #expect(!rescan.allows(at: 5))
        #expect(rescan.allows(at: 6))
        for _ in 0..<10 { rescan.missed(at: 100) }
        #expect(!rescan.allows(at: 100 + FramebufferRescan.maximum - 1))
        #expect(rescan.allows(at: 100 + FramebufferRescan.maximum))
        rescan.found()
        #expect(rescan.allows(at: 0))
        rescan.missed(at: 200)                  // a new miss starts over at the first delay
        #expect(rescan.allows(at: 200 + FramebufferRescan.first))
    }

    private let open = BrightnessWatchState.Gates(screensAsleep: false, locked: false, sessionInactive: false)

    /// "Screen unlocked" never arrived. Before, the watch stayed off until the next lock and
    /// unlock; now the next wake re-reads the lock state and the brightness readout comes back.
    @Test func aMissedUnlockIsRepairedByTheNextResume() {
        var state = BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: false)
        state.apply(.locked)
        state.apply(.screensSlept)
        state.apply(.screensWoke)               // no truth: the latch stays
        #expect(!state.isActive)
        state.apply(.screensSlept)
        state.apply(.screensWoke, truth: open)
        #expect(state.isActive)
    }

    @Test func aMissedWakeAndAStuckScreenSaverEndAtUnlock() {
        var state = BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: false)
        state.apply(.screenSaverStarted)
        state.apply(.systemSlept)
        state.apply(.locked)
        state.apply(.unlocked, truth: open)     // "did wake" and "screen saver stopped" were missed
        #expect(state.isActive)
    }

    /// Truth only opens gates: an event still closes them, and a resume while the system says
    /// the screen is locked keeps the watch off.
    @Test func truthNeverOpensWhatTheSystemSaysIsClosed() {
        var state = BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: false)
        state.apply(.locked)
        state.apply(.screensSlept)
        state.apply(.screensWoke, truth: .init(screensAsleep: false, locked: true, sessionInactive: false))
        #expect(!state.isActive)
        #expect(state.locked)
        // A screen-saver stop does not say the system is awake.
        var asleep = BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: false)
        asleep.apply(.systemSlept)
        asleep.apply(.screenSaverStopped, truth: open)
        #expect(asleep.systemAsleep)
    }
}
