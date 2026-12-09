import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// A tap backend that counts every call and never touches Core Audio.
@MainActor final class FakeTapBackend: AudioTapBackend {
    final class Session: AudioTapSession {
        let sink = AudioLevelSink(sampleRate: 48_000)
        let processes: [UInt32]
        private(set) var stopped = false
        private let onStop: @MainActor () -> Void

        init(processes: [UInt32], onStop: @escaping @MainActor () -> Void) {
            self.processes = processes
            self.onStop = onStop
        }

        func stop() {
            guard !stopped else { return }
            stopped = true
            onStop()
        }

        /// Feeds one 10 ms block of a constant level.
        func feed(_ level: Float) {
            var block = AudioLevelMath.Block()
            [Float](repeating: level, count: 960).withUnsafeBufferPointer { AudioLevelMath.accumulate($0, into: &block) }
            sink.ingest(block, seconds: 0.01)
        }
    }

    /// Audio processes per bundle ID.
    var running: [String: [UInt32]] = ["com.spotify.client": [41, 42]]
    var failNextStart: AudioTapError?
    private(set) var processLookups = 0
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var observersAdded = 0
    private(set) var observersActive = 0
    private(set) var sessions: [Session] = []
    private var handler: (@MainActor @Sendable (AudioSystemEvent) -> Void)?

    var live: Session? { sessions.last.flatMap { $0.stopped ? nil : $0 } }
    var activeTaps: Int { starts - stops - (failedStarts) }
    private var failedStarts = 0

    func processes(for target: AudioPlayerTarget) -> [UInt32] {
        processLookups += 1
        return running[target.bundleID] ?? []
    }

    func startTap(processes: [UInt32]) throws -> any AudioTapSession {
        starts += 1
        if let error = failNextStart {
            failNextStart = nil
            failedStarts += 1
            throw error
        }
        let session = Session(processes: processes) { [unowned self] in self.stops += 1 }
        sessions.append(session)
        return session
    }

    func observeSystem(_ handler: @escaping @MainActor @Sendable (AudioSystemEvent) -> Void) -> ObservationToken {
        observersAdded += 1
        observersActive += 1
        self.handler = handler
        return ObservationToken { [weak self] in
            performOnMain {
                self?.observersActive -= 1
                self?.handler = nil
            }
        }
    }

    func send(_ event: AudioSystemEvent) { handler?(event) }

    /// Every backend call so far: the idle budget is zero.
    var totalCalls: Int { processLookups + starts + observersAdded }
}

/// Counts repeating ticks; the test fires them by hand.
@MainActor final class FakeTicker {
    private(set) var created = 0
    private(set) var active = 0
    private(set) var intervals: [Double] = []
    private var tick: (@MainActor () -> Void)?

    func make(_ interval: Double, _ tick: @escaping @MainActor () -> Void) -> ObservationToken {
        created += 1
        active += 1
        intervals.append(interval)
        self.tick = tick
        return ObservationToken { [weak self] in
            performOnMain {
                self?.active -= 1
                self?.tick = nil
            }
        }
    }

    func fire(_ times: Int = 1) {
        for _ in 0..<times { tick?() }
    }
}

/// The live-waveform meter's lifecycle: a tap only while music shows on a visible Island with the
/// switch on and permission granted; torn down synchronously when any of them ends, on sleep,
/// lock, player quit and output change; honest permission states; no work while idle.
@MainActor @Suite struct AudioLevelMeterTests {
    let settings = InMemorySettings()
    let backend = FakeTapBackend()
    let ticker = FakeTicker()
    let meter: AudioLevelMeter
    let spotify = AudioPlayerTarget(bundleID: "com.spotify.client")

    init() {
        let ticker = self.ticker
        meter = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) })
    }

    /// Switch on, permission granted, Island visible, Spotify showing.
    func goLive() {
        settings.set(.islandAudioCapturePermission, .granted)
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
    }

    /// Feeds the running tap and ticks once: its first signal makes the meter live.
    func hearSignal(sourceLocation: SourceLocation = #_sourceLocation) {
        backend.live?.feed(0.5)
        ticker.fire()
        #expect(meter.state == .live, sourceLocation: sourceLocation)
    }

    func expectIdle(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!meter.isTapping, comment, sourceLocation: sourceLocation)
        #expect(!meter.isTicking, comment, sourceLocation: sourceLocation)
        #expect(backend.live == nil, comment, sourceLocation: sourceLocation)
        #expect(ticker.active == 0, comment, sourceLocation: sourceLocation)
        #expect(meter.levels == .silent, comment, sourceLocation: sourceLocation)
    }

    // MARK: Idle budget

    @Test func idleAtLaunchDoesNothing() {
        #expect(meter.state == .off)
        #expect(backend.totalCalls == 0)
        #expect(ticker.created == 0)
        #expect(settings.get(.islandLiveMusicWaveform) == false)        // opt-in
        #expect(settings.get(.islandAudioCapturePermission) == .undetermined)
    }

    @Test func noWorkUnlessEveryConditionHolds() {
        // Each partial combination: no Core Audio call, no listener, no timer.
        meter.start(for: spotify)
        meter.setIslandVisible(true)
        #expect(backend.totalCalls == 0)                               // switch off
        meter.stop()
        settings.set(.islandLiveMusicWaveform, true)
        #expect(backend.totalCalls == 0)                               // no music
        meter.setIslandVisible(false)
        meter.start(for: spotify)
        #expect(backend.totalCalls == 0)                               // Island hidden
        #expect(meter.state == .off)
        #expect(ticker.created == 0)
        #expect(backend.observersActive == 0)
    }

    @Test func neverAsksAtLaunchOrWithoutConsent() {
        // Switch off: music on a visible Island never taps, so never prompts.
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(backend.totalCalls == 0)
        meter.stop()
        // Relaunched with the switch already on and no verdict: nothing at launch; the switch is
        // the consent, so the tap made when music next plays asks, with no extra button (item 10).
        settings.set(.islandLiveMusicWaveform, true)
        let ticker = self.ticker
        let launched = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) })
        #expect(backend.starts == 0)
        launched.setIslandVisible(true)
        #expect(backend.starts == 0)
        launched.start(for: spotify)
        #expect(backend.starts == 1)
        #expect(launched.isAwaitingPermission)
        launched.stop()
    }

    @Test func turningTheSwitchOnIsTheConsentAndAsksWhenMusicShows() {
        settings.set(.islandLiveMusicWaveform, true)                   // the user's switch
        #expect(backend.totalCalls == 0)                               // nothing playing: nothing asked
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(backend.starts == 1)                                   // this tap prompts
        #expect(meter.isAwaitingPermission)
    }

    // MARK: Starting

    @Test func startsOnceWhenEveryConditionHolds() throws {
        goLive()
        #expect(meter.state == .unavailable(.noSignal))                // ambient until this tap hears signal
        #expect(backend.starts == 1)
        #expect(try #require(backend.live).processes == [41, 42])
        #expect(ticker.active == 1)
        #expect(ticker.intervals == [1.0 / 30])
        #expect(backend.observersActive == 1)
        // Repeating the same inputs changes nothing.
        meter.start(for: spotify)
        meter.setIslandVisible(true)
        settings.set(.islandLiveMusicWaveform, true)
        #expect(backend.starts == 1)
        #expect(ticker.created == 1)
    }

    @Test func conditionOrderDoesNotMatter() {
        settings.set(.islandAudioCapturePermission, .granted)
        meter.start(for: spotify)
        meter.setIslandVisible(true)
        #expect(backend.starts == 0)
        settings.set(.islandLiveMusicWaveform, true)
        #expect(backend.starts == 1)
        hearSignal()
    }

    @Test func publishesLevelsOnTheTick() throws {
        goLive()
        let session = try #require(backend.live)
        for _ in 0..<20 { session.feed(0.5) }
        #expect(meter.levels == .silent)                               // not until the tick
        ticker.fire()
        #expect(meter.levels.peak == 0.5)
        #expect(abs(meter.levels.rms - 0.5) < 0.01)
        #expect(meter.state == .live)
    }

    // MARK: Tearing down

    @Test func tearsDownWhenMusicStops() {
        goLive()
        backend.live?.feed(0.5)
        ticker.fire()
        meter.stop()
        expectIdle()
        #expect(meter.state == .off)
        #expect(backend.stops == 1)
        #expect(backend.observersActive == 0)
    }

    @Test func tearsDownWhenTheIslandHides() {
        goLive()
        meter.setIslandVisible(false)
        expectIdle()
        #expect(meter.state == .off)
        #expect(backend.observersActive == 0)
        meter.setIslandVisible(true)
        #expect(backend.starts == 2)
        hearSignal()
    }

    @Test func tearsDownWhenTheSwitchGoesOff() {
        goLive()
        meter.liveWaveformEnabled = false
        expectIdle()
        #expect(meter.state == .off)
        #expect(settings.get(.islandLiveMusicWaveform) == false)
        #expect(backend.observersActive == 0)
    }

    @Test func tearsDownOnSleepAndResumesOnWake() {
        goLive()
        backend.send(.willSleep)
        expectIdle()
        #expect(meter.state == .off)
        #expect(backend.observersActive == 1)                          // to hear the wake
        backend.send(.didWake)
        #expect(backend.starts == 2)
        hearSignal()
    }

    @Test func tearsDownOnLockAndDisplaySleepUntilBothEnd() {
        goLive()
        backend.send(.screenLocked)
        expectIdle()
        backend.send(.screensDidSleep)
        backend.send(.screenUnlocked)
        expectIdle("the displays still sleep")
        backend.send(.screensDidWake)
        #expect(meter.isTapping)
        #expect(backend.starts == 2)
    }

    @Test func rebuildsOnOutputDeviceChange() throws {
        goLive()
        let first = try #require(backend.live)
        backend.send(.defaultOutputChanged)
        #expect(first.stopped)
        #expect(backend.starts == 2)
        #expect(backend.live !== first)
        #expect(ticker.active == 1)
        hearSignal()
    }

    @Test func tearsDownWhenThePlayerQuitsAndResumesWhenItReturns() {
        goLive()
        backend.running["com.spotify.client"] = nil
        backend.send(.processesChanged)
        expectIdle()
        #expect(meter.state == .unavailable(.playerNotFound))
        backend.running["com.spotify.client"] = [77]
        backend.send(.processesChanged)
        #expect(backend.live?.processes == [77])
        hearSignal()
    }

    @Test func unrelatedProcessChangesDoNotRestart() {
        goLive()
        backend.running["com.apple.Music"] = [9]
        backend.send(.processesChanged)
        #expect(backend.starts == 1)
        backend.running["com.spotify.client"] = [41, 42, 43]         // a new helper
        backend.send(.processesChanged)
        #expect(backend.starts == 2)
        #expect(backend.live?.processes == [41, 42, 43])
    }

    @Test func switchingPlayersRebuilds() throws {
        goLive()
        backend.running["com.apple.Music"] = [9]
        let first = try #require(backend.live)
        meter.start(for: AudioPlayerTarget(bundleID: "com.apple.Music"))
        #expect(first.stopped)
        #expect(backend.live?.processes == [9])
        #expect(ticker.active == 1)
    }

    @Test func playerWithoutAudioProcessIsUnavailableAndRetriesOnlyOnEvents() {
        backend.running = [:]
        goLive()
        #expect(meter.state == .unavailable(.playerNotFound))
        #expect(backend.starts == 0)
        let lookups = backend.processLookups
        meter.setIslandVisible(true)                                   // no change
        #expect(backend.processLookups == lookups)
        expectIdle()
    }

    @Test func coreAudioFailureIsReportedWithoutRetryLoop() {
        backend.failNextStart = AudioTapError(.coreAudio(-50))
        goLive()
        #expect(meter.state == .unavailable(.coreAudio(-50)))
        expectIdle()
        backend.send(.processesChanged)                                // not a reason to retry
        backend.send(.didWake)
        #expect(backend.starts == 1)
        backend.send(.defaultOutputChanged)                            // a new device is
        #expect(backend.starts == 2)
        hearSignal()
    }

    // MARK: Permission

    @Test func grantingThroughTheFirstTap() throws {
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(meter.state == .needsPermission)
        meter.requestPermission()
        #expect(backend.starts == 1)                                   // this tap prompts
        #expect(meter.state == .needsPermission)
        #expect(meter.isAwaitingPermission)
        ticker.fire(30)                                                // a second of silence: still waiting
        #expect(meter.state == .needsPermission)
        try #require(backend.live).feed(0.3)
        ticker.fire()
        #expect(meter.state == .live)
        #expect(settings.get(.islandAudioCapturePermission) == .granted)
        #expect(!meter.isAwaitingPermission)
    }

    /// Review round 3: silence proves nothing, so it is only a soft "no live levels yet": nothing
    /// is stored, and the next play tries again.
    @Test func silenceAfterAskingIsSoftAndTheNextPlayTriesAgain() {
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        ticker.fire(Int(AudioLevelMeter.permissionVerdictSeconds * AudioLevelMeter.publishHz) - 1)
        #expect(meter.isTapping)
        ticker.fire()
        #expect(meter.state == .denied)
        #expect(settings.get(.islandAudioCapturePermission) == .undetermined)   // nothing stored
        expectIdle()
        #expect(backend.observersActive == 1)
        meter.setIslandVisible(false)                                   // hidden and shown: same play, no retry
        meter.setIslandVisible(true)
        #expect(backend.starts == 1)
        meter.stop()                                                    // the next play
        meter.start(for: spotify)
        #expect(backend.starts == 2)
        #expect(meter.isAwaitingPermission)
    }

    @Test func deniedNeverTapsUntilTheUserRetries() throws {
        settings.set(.islandAudioCapturePermission, .denied)
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(meter.state == .denied)
        #expect(backend.starts == 0)
        meter.stop()
        meter.start(for: spotify)
        #expect(backend.starts == 0)
        meter.requestPermission()                                     // "Try again" after Settings
        #expect(backend.starts == 1)
        try #require(backend.live).feed(0.5)
        ticker.fire()
        #expect(meter.state == .live)
        #expect(settings.get(.islandAudioCapturePermission) == .granted)
    }

    @Test func requestPermissionIsIgnoredOutsideItsStates() {
        meter.requestPermission()                                      // off
        #expect(backend.totalCalls == 0)
        goLive()
        meter.requestPermission()                                      // live
        #expect(backend.starts == 1)
    }

    @Test func switchingOffForgetsAPendingRequest() {
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        meter.requestPermission()
        settings.set(.islandLiveMusicWaveform, false)
        expectIdle()
        settings.set(.islandLiveMusicWaveform, true)
        #expect(meter.state == .needsPermission)
        #expect(backend.starts == 2)                                   // switching on again is the ask
    }

    /// Review round 3: a granted tap that hears silence (a pause) is not torn down for good: it
    /// ticks at 2 Hz and live levels come back with the music.
    @Test func grantedButSilentTapSlowsDownAndComesBackLive() throws {
        goLive()
        ticker.fire(Int(AudioLevelMeter.noSignalSeconds * AudioLevelMeter.publishHz))
        #expect(meter.state == .unavailable(.noSignal))
        #expect(settings.get(.islandAudioCapturePermission) == .granted)
        #expect(meter.isTapping)
        #expect(ticker.active == 1)
        #expect(ticker.intervals.last == 1 / AudioLevelMeter.quietHz)
        try #require(backend.live).feed(0.4)                            // the music is back
        ticker.fire()
        #expect(meter.state == .live)
        #expect(ticker.intervals.last == 1 / AudioLevelMeter.publishHz)
        #expect(backend.starts == 1)
    }

    @Test func heardSignalNeverGetsANoSignalVerdict() throws {
        goLive()
        try #require(backend.live).feed(0.5)
        ticker.fire(Int(AudioLevelMeter.noSignalSeconds * AudioLevelMeter.publishHz) + 10)
        #expect(meter.state == .live)                                  // heard once: never a no-signal verdict
        #expect(meter.isTapping)
    }

    /// Review of #102: a granted tap that hears exact zeros (permission revoked, a silent tap)
    /// never claims live, so the bars breathe instead of lying flat.
    @Test func grantedButSilentTapIsAmbientFromTheStartAndStays() throws {
        goLive()
        #expect(meter.state == .unavailable(.noSignal))
        #expect(IslandWaveformView.barsMode(meter.state, playing: true) == .ambient)
        try #require(backend.live).feed(0)
        ticker.fire(Int(AudioLevelMeter.liveFallbackSeconds * AudioLevelMeter.publishHz) * 3)
        #expect(meter.state == .unavailable(.noSignal))
        #expect(ticker.intervals.last == 1 / AudioLevelMeter.publishHz)
    }

    @Test func liveFallsBackToAmbientAfterShortExactSilenceAndComesBack() throws {
        goLive()
        hearSignal()
        #expect(IslandWaveformView.barsMode(meter.state, playing: true) == .live)
        // Exact zeros from now on.
        let session = try #require(backend.live)
        for _ in 0..<1500 { session.feed(0) }                          // 15 s of zeros: the peak decays away
        let fallback = Int(AudioLevelMeter.liveFallbackSeconds * AudioLevelMeter.publishHz)
        ticker.fire(fallback - 1)
        #expect(meter.state == .live)
        ticker.fire()
        #expect(meter.state == .unavailable(.noSignal))
        #expect(IslandWaveformView.barsMode(meter.state, playing: true) == .ambient)
        #expect(ticker.intervals.last == 1 / AudioLevelMeter.publishHz)   // still 30 Hz
        #expect(IslandWaveformView.barsMode(meter.state, playing: false) == .resting)   // a real pause rests
        session.feed(0.4)
        ticker.fire()
        #expect(meter.state == .live)
    }

    @Test func tearsDownWhileTheScreenSaverRunsAndResumesAfter() {
        goLive()
        backend.send(.screenSaverStarted)
        expectIdle()
        #expect(meter.state == .off)
        #expect(backend.observersActive == 1)                          // to hear it stop
        backend.send(.screenSaverStopped)
        #expect(meter.isTapping)
        #expect(backend.starts == 2)
    }

    // MARK: Budget

    @Test func idleAfterTeardownStaysAtZero() {
        goLive()
        meter.stop()
        let calls = backend.totalCalls
        backend.send(.processesChanged)                                // no listener any more: dropped
        meter.setIslandVisible(false)
        meter.setIslandVisible(true)
        settings.set(.islandLiveMusicWaveform, false)
        settings.set(.islandLiveMusicWaveform, true)
        #expect(backend.totalCalls == calls)
        #expect(ticker.active == 0)
        #expect(backend.observersActive == 0)
        #expect(backend.activeTaps == 0)
    }

    @Test func atMostOneTapAndOneTickEver() {
        goLive()
        for event in [AudioSystemEvent.defaultOutputChanged, .willSleep, .didWake, .screenLocked, .screenUnlocked,
                      .defaultOutputChanged] {
            backend.send(event)
            #expect(backend.activeTaps <= 1)
            #expect(ticker.active <= 1)
        }
        #expect(backend.activeTaps == 1)
        #expect(ticker.active == 1)
    }
}
