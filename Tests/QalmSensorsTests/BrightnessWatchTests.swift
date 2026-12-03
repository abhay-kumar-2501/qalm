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

    @Test func aFineStepCounts() {
        var detector = BrightnessChangeDetector()
        _ = detector.ingest(nits: 200, slider: 0.5, at: 0)
        do { let reported = detector.ingest(nits: 205, slider: 0.5 + 1.0 / 64, at: 0.2); #expect(reported) }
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

/// On this Mac: the watch starts and stops cleanly, and its sample carries `[nits, slider %]`.
/// Skipped on CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
struct BrightnessWatchLiveTests {
    @Test func watchInstallsAndRemovesAndSamplesTheCurrentState() {
        let probe = DisplayBrightnessWatchProbe()
        let descriptors = probe.discover()
        guard let descriptor = descriptors.first else { return }   // no built-in panel (lid closed)
        #expect(descriptor.maxDemand == .event)
        let reading = probe.sample().first
        #expect(reading?.id == "display.brightnessEvents")
        if let values = reading?.value.vector {
            #expect((1...2).contains(values.count))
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
}
