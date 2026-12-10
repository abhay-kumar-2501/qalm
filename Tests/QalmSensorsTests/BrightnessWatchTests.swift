import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// The brightness change watch behind the Island's brightness readout: which samples are a
/// change the user made, and the probe's contract (event-only, read-only).
@Suite struct BrightnessWatchTests {
    @Test func firstSampleIsTheCurrentStateNotAChange() {
        var detector = BrightnessChangeDetector()
        do { let reported = detector.ingest(nits: 242.36, slider: 0.7632, at: 0); #expect(!reported) }
        do { let reported = detector.ingest(nits: 242.36, slider: nil, at: 0.2); #expect(!reported) }      // unchanged
    }

    @Test func aKeyStepIsReportedAndTheRampFollowed() {
        var detector = BrightnessChangeDetector()
        _ = detector.ingest(nits: 242, slider: 0.75, at: 0)
        // One brightness key step: the slider moves 1/16 at once, the luminance follows.
        do { let reported = detector.ingest(nits: 260, slider: 0.8125, at: 0.2); #expect(reported) }
        do { let reported = detector.ingest(nits: 281, slider: 0.8125, at: 0.4); #expect(reported) }       // the ramp, within the burst
        do { let reported = detector.ingest(nits: 290, slider: 0.8125, at: 0.6); #expect(reported) }
        do { let reported = detector.ingest(nits: 290, slider: nil, at: 0.8); #expect(!reported) }          // settled: nothing new
    }

    @Test func autoBrightnessDriftIsNotReported() {
        var detector = BrightnessChangeDetector()
        var nits = 240.0, slider = 0.70, time = 0.0
        _ = detector.ingest(nits: nits, slider: slider, at: time)
        for _ in 0..<50 {
            // The room gets brighter: a slow ramp, well under one fine step per sample.
            nits += 1.2
            slider += 0.002
            time += 0.2
            do { let reported = detector.ingest(nits: nits, slider: slider, at: time); #expect(!reported) }
        }
    }

    @Test func aFineStepAloneIsNotReported() {
        // Key-like steps only (review S2): a 1/64 move is indistinguishable from a fast room change.
        var detector = BrightnessChangeDetector()
        _ = detector.ingest(nits: 200, slider: 0.5, at: 0)
        do { let reported = detector.ingest(nits: 205, slider: 0.5 + 1.0 / 64, at: 0.2); #expect(!reported) }
    }

    @Test func withoutTheSliderARelativeJumpCounts() {
        var detector = BrightnessChangeDetector()
        _ = detector.ingest(nits: 200, slider: nil, at: 0)
        do { let reported = detector.ingest(nits: 203, slider: nil, at: 0.2); #expect(!reported) }         // 1.5 %: drift
        do { let reported = detector.ingest(nits: 230, slider: nil, at: 0.4); #expect(reported) }          // 13 %: a key
    }

    @Test func theBurstEndsAfterOneAndAHalfSeconds() {
        var detector = BrightnessChangeDetector()
        _ = detector.ingest(nits: 200, slider: 0.5, at: 0)
        do { let reported = detector.ingest(nits: 230, slider: 0.5625, at: 0.2); #expect(reported) }
        do { let reported = detector.ingest(nits: 231, slider: 0.5635, at: 2.0); #expect(!reported) }       // small and after the burst
    }

    @Test func nitsMovedGatesTheSliderRead() {
        var detector = BrightnessChangeDetector()
        #expect(detector.nitsMoved(100))   // nothing seen yet
        _ = detector.ingest(nits: 100, slider: 0.5, at: 0)
        #expect(!detector.nitsMoved(100.2))
        #expect(detector.nitsMoved(101))
    }

    @Test func probeIsEventOnlyAndDeclaresOneLeaf() {
        #expect(DisplayBrightnessWatchProbe.metricIDs == ["display.brightnessEvents"])
        #expect(DisplayBrightnessWatchProbe.isUndocumented)
        #expect(DisplayBrightnessWatchProbe().hasEvents)
        #expect(DisplayProbes.factories.contains { $0.id == DisplayBrightnessWatchProbe.id })
    }
}

/// On a Mac with a built-in panel: the watch starts and stops cleanly, and its sample carries
/// `[nits, slider %]`. Read-only, but it registers with the real DisplayServices and the real
/// workspace and distributed notification centers, so it is skipped on CI: the shared test
/// process there must not hold real system registrations (since this ran on CI the whole test
/// step stopped making progress and hit its time limit). Skipped, visibly, where there is no
/// built-in panel (a desktop Mac, the lid closed).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "touches the real display services; local only"),
       .enabled(if: DisplayList.builtIn() != nil, "needs an active built-in panel"))
struct BrightnessWatchLiveTests {
    @Test func watchInstallsAndRemovesAndSamplesTheCurrentState() throws {
        let probe = DisplayBrightnessWatchProbe()
        let descriptor = try #require(probe.discover().first)
        #expect(descriptor.maxDemand == .event)
        let reading = probe.sample().first
        #expect(reading?.id == "display.brightnessEvents")
        if let values = reading?.value.vector {
            #expect((1...3).contains(values.count))
            #expect(values[0] >= 0 && values[0] <= 2000)
        }
        probe.startEvents { _ in }
        probe.stopEvents()
        probe.startEvents { _ in }
        probe.stopEvents()
        probe.stopEvents()
    }
}

/// Gating of the brightness watch: no sampling while locked or asleep, and a baseline on resume.
@Suite struct BrightnessWatchGateTests {
    @Test func gatedWhileLockedOrAsleepAndActiveOtherwise() {
        var state = BrightnessWatchState()
        #expect(state.isActive)
        do { let changed = state.apply(.locked); #expect(changed) }
        #expect(!state.isActive)
        do { let changed = state.apply(.screensSlept); #expect(!changed) }      // already gated: no change in active state
        do { let changed = state.apply(.unlocked); #expect(!changed) }          // screens still asleep
        do { let changed = state.apply(.screensWoke); #expect(changed) }
        #expect(state.isActive)
        do { let changed = state.apply(.systemSlept); #expect(changed) }
        #expect(!state.isActive)
        do { let changed = state.apply(.systemWoke); #expect(changed) }
        #expect(state.isActive)
    }

    @Test func noSamplesAreReportedWhileGated() {
        var state = BrightnessWatchState()
        _ = state.ingest(nits: 200, slider: 0.5, at: 0)
        state.apply(.screensSlept)
        #expect(!state.nitsMoved(400))
        do { let reported = state.ingest(nits: 400, slider: 0.9, at: 0.2); #expect(!reported) }
    }

    @Test func firstSampleAfterResumeIsABaselineNotAPeek() {
        var state = BrightnessWatchState()
        _ = state.ingest(nits: 200, slider: 0.5, at: 0)
        state.apply(.locked)
        // The brightness changed while away (e.g. the screen woke at another level).
        state.apply(.unlocked)
        let first = state.ingest(nits: 320, slider: 0.8, at: 100)
        #expect(!first)
        // A real change after the baseline is reported again.
        let next = state.ingest(nits: 340, slider: 0.875, at: 100.2)
        #expect(next)
    }

    @Test func resumeDoesNotCarryAnOldBurst() {
        var state = BrightnessWatchState()
        _ = state.ingest(nits: 200, slider: 0.5, at: 0)
        do { let r = state.ingest(nits: 230, slider: 0.5625, at: 0.2); #expect(r) }   // burst open
        state.apply(.systemSlept)
        state.apply(.systemWoke)
        _ = state.ingest(nits: 230, slider: 0.5625, at: 0.4)                           // baseline
        do { let r = state.ingest(nits: 233, slider: 0.5625, at: 0.6); #expect(!r) }   // no burst left
    }

    // MARK: step (the watch tick): the slider is read every tick, nits optional

    @Test func aKeyStepIsReportedEvenWhenTheLuminancePropertyDoesNotMove() {
        // The bug: the slider was read only after the framebuffer luminance moved, so a key press
        // the luminance did not (yet) reflect was never reported and no readout ever showed.
        var state = BrightnessWatchState()
        #expect(state.step(nits: 190, slider: 0.65, at: 0) == nil)                 // baseline
        #expect(state.step(nits: 190, slider: 0.7125, at: 0.2) == [190, 71.25, 0])  // one key step
    }

    @Test func withoutTheLuminanceTheNitsAreEstimatedAndFlagged() {
        var state = BrightnessWatchState()
        #expect(state.step(nits: nil, slider: 0.5, at: 0) == nil)
        let event = state.step(nits: nil, slider: 0.5625, at: 0.2)
        #expect(event?.count == 3)
        #expect(event?[2] == 1)
        #expect(abs((event?[0] ?? 0) - DisplayFormat.estimatedNits(slider: 0.5625)) < 0.001)
    }

    @Test func nothingReadableEmitsNothing() {
        var state = BrightnessWatchState()
        #expect(state.step(nits: nil, slider: nil, at: 0) == nil)
        #expect(state.step(nits: nil, slider: nil, at: 0.2) == nil)
    }

    @Test func ambientDriftThroughStepIsNotReported() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 200, slider: 0.6, at: 0)
        for i in 1...20 {
            let t = Double(i) * 0.2
            #expect(state.step(nits: 200 + Double(i) * 0.6, slider: 0.6 + Double(i) * 0.0005, at: t) == nil)
        }
    }

    @Test func eventVectorRoundTrips() {
        let decoded = BrightnessEvent.decode(.vector([312, 62, 1]))
        #expect(decoded?.nits == 312)
        #expect(decoded?.percent == 62)
        #expect(decoded?.estimated == true)
        #expect(BrightnessEvent.decode(.vector([312, 62]))?.estimated == false)
        #expect(BrightnessEvent.decode(.vector([312]))?.percent == nil)
    }

    @Test func aKeyStepThatRampsOverSeveralSamplesIsReported() {
        // The slider reports the animated level: one 1/16 key step spread over five 0.2 s samples
        // moves 0.0125 per sample, under `jump` each time. It must still read as a key press.
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        var reported = false
        for i in 1...5 {
            let slider = 0.65 - Double(i) * 0.0125
            if state.step(nits: 500 * pow(slider, 2.2), slider: slider, at: Double(i) * 0.2) != nil { reported = true }
        }
        #expect(reported)
    }

    @Test func measuredAutoBrightnessRampIsNotReported() {
        // Recorded on a MacBook Air (Mac16,12, macOS 26): auto-brightness moved the slider about
        // 0.002 and the luminance about 0.7 nits per 0.2 s sample, for seconds on end.
        var state = BrightnessWatchState()
        for i in 0...40 {
            let slider = 0.651 - Double(i) * 0.0018
            #expect(state.step(nits: 190 - Double(i) * 0.7, slider: slider, at: Double(i) * 0.2) == nil)
        }
    }

    @Test func aFastAmbientRampIsNotReported() {
        // 2.5 %/s of slider (a fast room change), luminance following the panel curve.
        var state = BrightnessWatchState()
        for i in 0...40 {
            let slider = 0.3 + Double(i) * 0.005
            #expect(state.step(nits: 500 * pow(slider, 2.2), slider: slider, at: Double(i) * 0.2) == nil)
        }
    }

    @Test func thePanelReadaptingAfterWakeIsNotReported() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        state.apply(.systemSlept)
        state.apply(.systemWoke)
        #expect(state.step(nits: 120, slider: 0.55, at: 100) == nil)        // baseline
        #expect(state.step(nits: 190, slider: 0.65, at: 100.4) == nil)      // re-adapting: settle
        _ = state.step(nits: 190, slider: nil, at: 102)                      // idle tick
        #expect(state.step(nits: 215, slider: 0.7125, at: 103) != nil)      // a key press after it
    }

    @Test func cadenceIsOneHertzIdleFiveHertzForOneSecondAfterAMove() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        #expect(state.interval(at: 0) == BrightnessWatchState.burstInterval)   // first sample counts as a move
        #expect(state.interval(at: 2.1) == BrightnessWatchState.idleInterval)
        #expect(!state.readsSlider(nits: 190, at: 3))                           // idle: luminance only
        _ = state.step(nits: 190, slider: nil, at: 3)
        #expect(state.interval(at: 3) == BrightnessWatchState.idleInterval)
        #expect(state.readsSlider(nits: 200, at: 4))                            // it moved
        _ = state.step(nits: 200, slider: 0.67, at: 4)
        #expect(state.interval(at: 4) == BrightnessWatchState.burstInterval)
        #expect(state.readsSlider(nits: 200, at: 4.2))
        #expect(state.interval(at: 5.01) == BrightnessWatchState.idleInterval)  // back after 1 s quiet
    }

    // MARK: Live tracking (PR 1b)

    @Test func aReportedChangeTracksAtThirtyHertzUntilOneSecondAfterTheLast() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        _ = state.step(nits: 190, slider: nil, at: 1.5)                       // idle tick, nothing moved
        #expect(state.interval(at: 1.5) == BrightnessWatchState.idleInterval)
        #expect(state.step(nits: 215, slider: 0.7125, at: 2.5) != nil)       // a key press, caught by the idle read
        #expect(state.interval(at: 2.5) == BrightnessWatchState.liveInterval)
        #expect(BrightnessWatchState.liveInterval <= 1.0 / 30 + 1e-9)
        #expect(state.interval(at: 3.49) == BrightnessWatchState.liveInterval)
        #expect(state.interval(at: 3.51) == BrightnessWatchState.idleInterval)  // stops ~1 s after the last
    }

    @Test func aHeldKeyIsReportedStepByStepInOrderAndTheFinalValueAlwaysLands() {
        // Held brightness-up, sampled at 30 Hz: three 1/16 steps animate in, then a slow tail that
        // moves under the noise floor per sample but adds up. Every report is in order and the
        // last report is the settled value.
        var state = BrightnessWatchState()
        _ = state.step(nits: 120, slider: 0.5, at: 0)
        var slider = 0.5
        var time = 1.0
        var reported: [Double] = []
        let target = 0.5 + 3 * 0.0625
        while slider < target - 1e-9 {
            slider = min(target, slider + 0.008)
            if let out = state.step(nits: 500 * pow(slider, 2.2), slider: slider, at: time) { reported.append(out[1]) }
            time += BrightnessWatchState.liveInterval
        }
        var nits = 500 * pow(slider, 2.2)
        for _ in 0..<6 {   // the tail: under `sliderEpsilon` and `nitsEpsilon` per sample
            slider += 0.0015
            nits += 0.3
            if let out = state.step(nits: nits, slider: slider, at: time) { reported.append(out[1]) }
            time += BrightnessWatchState.liveInterval
        }
        #expect(reported.count >= 15)
        #expect(reported == reported.sorted())                     // in order
        #expect(abs((reported.last ?? 0) - slider * 100) < 0.2)     // the final value shows
    }

    @Test func theSystemNotificationStartsLookingAtOnceButNeverWhileGated() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        #expect(state.interval(at: 5) == BrightnessWatchState.idleInterval)
        state.notified(at: 5)
        #expect(state.interval(at: 5) == BrightnessWatchState.burstInterval)
        #expect(state.readsSlider(nits: 190, at: 5.1))
        #expect(state.interval(at: 6.01) == BrightnessWatchState.idleInterval)
        state.apply(.locked)
        state.notified(at: 7)
        #expect(!state.readsSlider(nits: 190, at: 7))
    }

    @Test func idleCostsOnlyTheOneHertzLuminanceRead() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        for i in 2...30 {
            let t = Double(i)
            #expect(!state.readsSlider(nits: 190, at: t))
            #expect(state.step(nits: 190, slider: nil, at: t) == nil)
            #expect(state.interval(at: t) == BrightnessWatchState.idleInterval)
        }
    }

    @Test func roomDriftAfterAKeyPressLetsTheFastCadenceEnd() {
        // A key press is reported, then auto-brightness keeps drifting under the noise floor per
        // 30 Hz sample: the drift catches up at most until the burst ends, never renews it.
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        #expect(state.step(nits: 215, slider: 0.7125, at: 1) != nil)
        var t = 1.0, slider = 0.7125, nits = 215.0
        var lastReport = 1.0
        while t < 8 {
            t += BrightnessWatchState.liveInterval
            slider += 0.0003   // ~0.0018 per 0.2 s
            nits += 0.12
            if state.step(nits: nits, slider: slider, at: t) != nil { lastReport = t }
        }
        #expect(lastReport < 1 + BrightnessChangeDetector.burst + 0.05)
        #expect(state.interval(at: t) != BrightnessWatchState.liveInterval)
    }

    // MARK: CE-5: seeded gates, start settles, no false press after silent drift

    @Test func silentDriftThenANotificationIsNotAKeyPress() {
        // Auto-brightness drifts the slider well past one key step while the idle reads see the
        // luminance move under the noise floor each second (so the slider is never read). A
        // notification then reads the slider: that is drift, not a press.
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        var nits = 190.0
        for i in 2...61 {
            nits -= 0.3
            #expect(!state.readsSlider(nits: nits, at: Double(i)))
            #expect(state.step(nits: nits, slider: nil, at: Double(i)) == nil)
        }
        state.notified(at: 62)
        #expect(state.step(nits: nits - 0.3, slider: 0.59, at: 62) == nil)
        #expect(state.step(nits: nits - 0.3, slider: 0.59, at: 62.2) == nil)
        // A real key step after it is still reported.
        #expect(state.step(nits: 150, slider: 0.5275, at: 62.4) != nil)
    }

    @Test func startingWhileLockedDoesNotRead() {
        let state = BrightnessWatchState.starting(screensAsleep: false, locked: true, sessionInactive: false)
        #expect(!state.isActive)
        #expect(!state.readsSlider(nits: 190, at: 0))
        #expect(!BrightnessWatchState.starting(screensAsleep: true, locked: false, sessionInactive: false).isActive)
        #expect(!BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: true).isActive)
    }

    @Test func startingIsAResumeSoThePanelReadaptingIsNotReported() {
        // A watch started at wake (the hub rediscovers displays then) must not report the panel
        // settling as a key press.
        var state = BrightnessWatchState.starting(screensAsleep: false, locked: false, sessionInactive: false)
        #expect(state.step(nits: 120, slider: 0.55, at: 0) == nil)          // baseline
        #expect(state.step(nits: 190, slider: 0.65, at: 0.4) == nil)        // re-adapting: settle
        _ = state.step(nits: 190, slider: nil, at: 2.5)
        #expect(state.step(nits: 215, slider: 0.7125, at: 3) != nil)        // a key press after it
    }

    @Test func gatedWhileTheSessionIsSwitchedOutOrTheScreenSaverRuns() {
        var state = BrightnessWatchState()
        _ = state.step(nits: 190, slider: 0.65, at: 0)
        do { let changed = state.apply(.sessionResigned); #expect(changed) }
        #expect(!state.isActive)
        do { let changed = state.apply(.sessionActivated); #expect(changed) }
        #expect(state.isActive)
        do { let changed = state.apply(.screenSaverStarted); #expect(changed) }
        #expect(!state.isActive)
        state.notified(at: 2)
        #expect(!state.readsSlider(nits: 190, at: 2))
        do { let changed = state.apply(.screenSaverStopped); #expect(changed) }
        #expect(state.isActive)
        #expect(!state.detector.hasBaseline)                                // resumed: a fresh baseline
    }

    @Test func autoBrightnessNeverTriggersTheThirtyHertzCadence() {
        var state = BrightnessWatchState()
        for i in 0...40 {
            let t = Double(i) * 0.2
            let slider = 0.651 - Double(i) * 0.0018
            _ = state.step(nits: 190 - Double(i) * 0.7, slider: slider, at: t)
            #expect(state.interval(at: t) != BrightnessWatchState.liveInterval)
        }
    }
}
