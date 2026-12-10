import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmIsland

/// A tap backend that counts every call and never touches Core Audio. Thread-safe: the meter
/// calls `processes(for:)` and `startTap` on its worker queue.
final class FakeTapBackend: AudioTapBackend {
    final class Session: AudioTapSession {
        let sink = AudioLevelSink(sampleRate: 48_000)
        let processes: [UInt32]
        private let stoppedFlag = Mutex(false)
        private let onStop: @Sendable (_ onMain: Bool) -> Void

        init(processes: [UInt32], onStop: @escaping @Sendable (_ onMain: Bool) -> Void) {
            self.processes = processes
            self.onStop = onStop
        }

        var stopped: Bool { stoppedFlag.withLock { $0 } }

        func stop() {
            let first = stoppedFlag.withLock { stopped in
                defer { stopped = true }
                return !stopped
            }
            if first { onStop(Thread.isMainThread) }
        }

        /// Feeds one 10 ms block of a constant level.
        func feed(_ level: Float) {
            var block = AudioLevelMath.Block()
            [Float](repeating: level, count: 960).withUnsafeBufferPointer { AudioLevelMath.accumulate($0, into: &block) }
            sink.ingest(block, seconds: 0.01)
        }
    }

    private struct State {
        var running: [String: [UInt32]] = ["com.spotify.client": [41, 42]]
        var failNextStart: AudioTapError?
        var failEveryStart: AudioTapError?
        var processLookups = 0
        var starts = 0
        var stops = 0
        var failedStarts = 0
        var observersAdded = 0
        var observersActive = 0
        var mainThreadCalls = 0
        var listenerCalls = 0
        var outputQueries = 0
        var silent: Set<UInt32> = []
        var sessions: [Session] = []
        var handler: (@MainActor @Sendable (AudioSystemEvent) -> Void)?
    }

    private let state = Mutex(State())
    /// `startTap` waits on this before it returns: a busy coreaudiod. For `startBlockSeconds` at
    /// most, or, with nil, until the test signals it (no time cap that could run out first).
    private let startGate: DispatchSemaphore?
    private let startBlockSeconds: Double?
    /// Signalled once per create as it starts to wait on `startGate`.
    private let createEntered = DispatchSemaphore(value: 0)
    private let blocked = Atomic<Int>(0)

    init(startGate: DispatchSemaphore? = nil, startBlockSeconds: Double? = 2) {
        self.startGate = startGate
        self.startBlockSeconds = startBlockSeconds
    }

    /// Creates that have entered `startTap` and are still waiting on the gate.
    var blockedCreates: Int { blocked.load(ordering: .sequentiallyConsistent) }

    /// Waits, off the main thread, until a create has entered `startTap` and blocks on the gate.
    func createHasBlocked() async {
        let entered = createEntered
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                entered.wait()
                done.resume()
            }
        }
    }

    /// Audio processes per bundle ID.
    var running: [String: [UInt32]] {
        get { state.withLock { $0.running } }
        set { state.withLock { $0.running = newValue } }
    }
    var failNextStart: AudioTapError? {
        get { state.withLock { $0.failNextStart } }
        set { state.withLock { $0.failNextStart = newValue } }
    }
    /// Every start fails with this until cleared.
    var failEveryStart: AudioTapError? {
        get { state.withLock { $0.failEveryStart } }
        set { state.withLock { $0.failEveryStart = newValue } }
    }
    var processLookups: Int { state.withLock { $0.processLookups } }
    /// Taps (each with its private aggregate device) asked for.
    var starts: Int { state.withLock { $0.starts } }
    /// Taps (each with its private aggregate device) destroyed.
    var stops: Int { state.withLock { $0.stops } }
    var observersAdded: Int { state.withLock { $0.observersAdded } }
    var observersActive: Int { state.withLock { $0.observersActive } }
    var sessions: [Session] { state.withLock { $0.sessions } }
    /// Core Audio work (process reads, output queries, listener adds and removes, tap creates
    /// and destroys) that ran on the main thread. Zero with a real worker queue; the `.inline`
    /// test worker runs everything on main.
    var mainThreadCalls: Int { state.withLock { $0.mainThreadCalls } }
    /// Core Audio listener adds and removes.
    var listenerCalls: Int { state.withLock { $0.listenerCalls } }
    /// Processes that exist but play to no output (a helper that only appeared).
    var silent: Set<UInt32> {
        get { state.withLock { $0.silent } }
        set { state.withLock { $0.silent = newValue } }
    }

    var live: Session? { sessions.last.flatMap { $0.stopped ? nil : $0 } }
    var activeTaps: Int { state.withLock { $0.starts - $0.stops - $0.failedStarts } }

    func processes(for target: AudioPlayerTarget) -> [UInt32] {
        let onMain = Thread.isMainThread
        return state.withLock { state in
            state.processLookups += 1
            if onMain { state.mainThreadCalls += 1 }
            return state.running[target.bundleID] ?? []
        }
    }

    func startTap(processes: [UInt32]) throws -> any AudioTapSession {
        let onMain = Thread.isMainThread
        if let startGate {
            blocked.add(1, ordering: .sequentiallyConsistent)
            createEntered.signal()
            if let startBlockSeconds {
                _ = startGate.wait(timeout: .now() + startBlockSeconds)
            } else {
                startGate.wait()
            }
            blocked.subtract(1, ordering: .sequentiallyConsistent)
        }
        let failure = state.withLock { state -> AudioTapError? in
            if onMain { state.mainThreadCalls += 1 }
            state.starts += 1
            let error = state.failNextStart ?? state.failEveryStart
            state.failNextStart = nil
            if error != nil { state.failedStarts += 1 }
            return error
        }
        if let failure { throw failure }
        let session = Session(processes: processes) { [weak self] onMain in
            self?.state.withLock { state in
                state.stops += 1
                if onMain { state.mainThreadCalls += 1 }
            }
        }
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func runningOutput(_ processes: [UInt32]) -> Set<UInt32> {
        let onMain = Thread.isMainThread
        return state.withLock { state in
            state.outputQueries += 1
            if onMain { state.mainThreadCalls += 1 }
            return Set(processes).subtracting(state.silent)
        }
    }

    /// The handler is live at once (tests send events right after); the Core Audio listener add
    /// and remove go through `worker`, as in the real backend, and count toward `mainThreadCalls`.
    @MainActor func observeSystem(on worker: AudioTapWorker,
                                  _ handler: @escaping @MainActor @Sendable (AudioSystemEvent) -> Void) -> ObservationToken {
        state.withLock { state in
            state.observersAdded += 1
            state.observersActive += 1
            state.handler = handler
        }
        worker.run { [weak self] in self?.recordListenerCall() }
        return ObservationToken { [weak self] in
            self?.state.withLock { state in
                state.observersActive -= 1
                state.handler = nil
            }
            worker.run { [weak self] in self?.recordListenerCall() }
        }
    }

    private func recordListenerCall() {
        let onMain = Thread.isMainThread
        state.withLock { state in
            state.listenerCalls += 1
            if onMain { state.mainThreadCalls += 1 }
        }
    }

    @MainActor func send(_ event: AudioSystemEvent) {
        let handler = state.withLock { $0.handler }
        handler?(event)
    }

    /// Every backend call so far: the idle budget is zero.
    var totalCalls: Int { state.withLock { $0.processLookups + $0.starts + $0.observersAdded } }
}

extension AudioTapWorker {
    /// Runs each job at once on the calling (main) thread and delivers inline: the meter's async
    /// steps happen within the call, so tests read the result right after.
    static let inline = AudioTapWorker(run: { job in job() }, deliver: { body in MainActor.assumeIsolated { body() } })
}

/// A worker whose jobs wait until the test drains them on the main thread: a build in flight.
final class ManualTapWorker: Sendable {
    private let jobs = Mutex<[@Sendable () -> Void]>([])

    var pending: Int { jobs.withLock { $0.count } }

    var worker: AudioTapWorker {
        AudioTapWorker(run: { job in self.jobs.withLock { $0.append(job) } },
                       deliver: { body in MainActor.assumeIsolated { body() } })
    }

    /// Runs every job, and every job they hand in, in order.
    @MainActor func drain() {
        while let job = jobs.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { job() }
    }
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

/// The live-waveform meter's lifecycle: a tap made only while music shows on a visible Island with
/// the switch on and permission granted; kept through transient faces, Space switches and a hidden
/// Island; torn down after the music stays gone for the grace period, and at once on switch-off,
/// sleep, lock, player quit and output change; honest permission states; no work while idle.
@MainActor @Suite struct AudioLevelMeterTests {
    let settings = InMemorySettings()
    let backend = FakeTapBackend()
    let ticker = FakeTicker()
    let scheduler = ManualScheduler()
    let meter: AudioLevelMeter
    let spotify = AudioPlayerTarget(bundleID: "com.spotify.client")

    init() {
        let ticker = self.ticker
        meter = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) },
                                scheduler: scheduler, worker: .inline)
    }

    /// Waits out the grace period: the music really stopped.
    func passGracePeriod() {
        scheduler.advance(by: AudioLevelMeter.teardownGraceSeconds)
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
        let launched = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) },
                                       scheduler: scheduler, worker: .inline)
        #expect(backend.starts == 0)
        launched.setIslandVisible(true)
        #expect(backend.starts == 0)
        launched.start(for: spotify)
        #expect(backend.starts == 1)
        #expect(launched.isAwaitingPermission)
        launched.stop(immediately: true)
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

    /// Freeze hunt, finding 1 (b): only a real stop, after the grace period, tears the tap down,
    /// and only once.
    @Test func tearsDownOnceOnlyAfterTheMusicStaysGoneForTheGracePeriod() {
        goLive()
        hearSignal()
        meter.stop()
        #expect(meter.state == .off)
        #expect(!meter.isTicking)                                      // the waveform pauses at once
        #expect(meter.isTapping)                                       // the tap waits out the grace period
        #expect(meter.isTeardownPending)
        scheduler.advance(by: AudioLevelMeter.teardownGraceSeconds - 0.5)
        #expect(backend.stops == 0)
        scheduler.advance(by: 0.5)
        expectIdle()
        #expect(backend.stops == 1)
        #expect(backend.observersActive == 0)
        #expect(scheduler.pending == 0)
        scheduler.advance(by: 3600)                                    // nothing more, ever
        #expect(backend.stops == 1)
        #expect(backend.starts == 1)
    }

    /// Freeze hunt, finding 1 (a): a volume key's face on top of the music, a full-screen Space
    /// and a hidden Island only pause the waveform. One tap and one aggregate device for the whole
    /// play, none destroyed: no device-list change reaches the Mac's audio apps per key press.
    @Test func aVolumeKeyASpaceSwitchAndAHiddenIslandNeverRebuildTheTap() {
        goLive()
        hearSignal()
        for _ in 0..<5 {
            // A volume key: its face outranks the music for 1.6 s, then the music is back.
            meter.setIslandVisible(false)
            meter.stop()
            #expect(!meter.isTicking)
            scheduler.advance(by: 1.6)
            meter.start(for: spotify)
            meter.setIslandVisible(true)
            #expect(meter.isTicking)
        }
        // A full-screen Space: the Island hides while the music plays on, for a long time.
        meter.setIslandVisible(false)
        #expect(!meter.isTicking)
        #expect(ticker.active == 0)
        scheduler.advance(by: 600)
        meter.setIslandVisible(true)
        // The user hides the Island, then shows it again.
        meter.setIslandVisible(false)
        meter.setIslandVisible(true)
        #expect(backend.starts == 1)                                   // one tap, one aggregate device
        #expect(backend.stops == 0)                                    // never destroyed
        #expect(backend.processLookups == 1)
        #expect(backend.observersAdded == 1)
        #expect(ticker.active == 1)
        hearSignal()
    }

    @Test func hidingTheIslandPausesTheTickAndKeepsTheTap() throws {
        goLive()
        hearSignal()
        let session = try #require(backend.live)
        meter.setIslandVisible(false)
        #expect(!meter.isTicking)
        #expect(meter.isTapping)
        #expect(backend.observersActive == 1)
        meter.setIslandVisible(true)
        #expect(backend.live === session)
        #expect(ticker.active == 1)
        hearSignal()
    }

    @Test func noTapIsEverMadeForAHiddenIsland() {
        settings.set(.islandAudioCapturePermission, .granted)
        settings.set(.islandLiveMusicWaveform, true)
        meter.start(for: spotify)
        #expect(backend.totalCalls == 0)
        meter.setIslandVisible(true)
        #expect(backend.starts == 1)
    }

    @Test func anotherPlayerWithinTheGracePeriodGetsItsOwnTap() throws {
        goLive()
        let first = try #require(backend.live)
        backend.running["com.apple.Music"] = [9]
        meter.stop()
        meter.start(for: AudioPlayerTarget(bundleID: "com.apple.Music"))
        #expect(first.stopped)
        #expect(backend.live?.processes == [9])
        #expect(!meter.isTeardownPending)
    }

    @Test func stoppingImmediatelySkipsTheGracePeriod() {
        goLive()
        meter.stop(immediately: true)
        expectIdle()
        #expect(backend.stops == 1)
        #expect(backend.observersActive == 0)
        #expect(scheduler.pending == 0)
    }

    @Test func sleepDuringTheGracePeriodKeepsTheGraceTimer() {
        goLive()
        meter.stop()
        backend.send(.willSleep)
        #expect(meter.isTapping)
        #expect(meter.isTeardownPending)
        backend.send(.didWake)                                         // the music face is still gone
        passGracePeriod()
        expectIdle()
        #expect(backend.stops == 1)
        #expect(backend.starts == 1)
        meter.start(for: spotify)                                      // a new play
        #expect(backend.starts == 2)
    }

    @Test func tearsDownWhenTheSwitchGoesOff() {
        goLive()
        meter.liveWaveformEnabled = false
        expectIdle()
        #expect(meter.state == .off)
        #expect(settings.get(.islandLiveMusicWaveform) == false)
        #expect(backend.observersActive == 0)
    }

    /// Pauses: the tick stops, the tap stays, nothing is destroyed; the state is left as it was.
    func expectPaused(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(meter.isTapping, comment, sourceLocation: sourceLocation)
        #expect(!meter.isTicking, comment, sourceLocation: sourceLocation)
        #expect(ticker.active == 0, comment, sourceLocation: sourceLocation)
        #expect(backend.stops == 0, comment, sourceLocation: sourceLocation)
        #expect(backend.observersActive == 1, comment, sourceLocation: sourceLocation)   // to hear the resume
    }

    /// H4: sleep pauses the meter without tearing the tap down. Review of #132: after a real
    /// sleep the HAL may not restart IO on the old aggregate device, so wake rebuilds once.
    @Test func sleepPausesAndWakeRebuildsOnce() throws {
        goLive()
        hearSignal()
        let session = try #require(backend.live)
        backend.send(.willSleep)
        expectPaused()
        backend.send(.didWake)
        #expect(session.stopped)
        #expect(backend.starts == 2)
        #expect(backend.activeTaps == 1)
        #expect(ticker.active == 1)
        hearSignal()
        backend.send(.didWake)                                         // a wake without a sleep: nothing
        #expect(backend.starts == 2)
    }

    /// Waking into the lock screen rebuilds at the unlock, not before.
    @Test func wakeIntoTheLockScreenRebuildsAtTheUnlock() {
        goLive()
        backend.send(.willSleep)
        backend.send(.screenLocked)
        backend.send(.didWake)
        #expect(backend.stops == 1)                                    // the old tap goes, off main
        #expect(!meter.isTapping)
        #expect(backend.starts == 1)
        backend.send(.screenUnlocked)
        #expect(backend.starts == 2)
        hearSignal()
    }

    /// Review of #132: time asleep or locked never counts toward the soft "no permission" verdict.
    @Test func timeAsleepNeverCountsTowardTheSoftDenial() {
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(meter.isAwaitingPermission)
        let verdict = Int(AudioLevelMeter.permissionVerdictSeconds * AudioLevelMeter.publishHz)
        ticker.fire(verdict - 10)
        backend.send(.screenLocked)
        backend.send(.screenUnlocked)
        ticker.fire(verdict - 1)                                       // a fresh window after the unlock
        #expect(meter.state == .needsPermission)
        ticker.fire()
        #expect(meter.state == .denied)
    }

    /// H4: lock and displays off pause until both end; unlock resumes on the same tap.
    @Test func lockAndDisplaySleepPauseUntilBothEnd() {
        goLive()
        backend.send(.screenLocked)
        expectPaused()
        backend.send(.screensDidSleep)
        backend.send(.screenUnlocked)
        expectPaused("the displays still sleep")
        backend.send(.screensDidWake)
        #expect(meter.isTicking)
        #expect(backend.starts == 1)
        #expect(backend.stops == 0)
        hearSignal()
    }

    /// H4: nothing is made while asleep or locked; the first tap waits for the unlock.
    @Test func noTapIsMadeWhileLocked() {
        goLive()
        backend.running["com.apple.Music"] = [9]
        backend.send(.screenLocked)
        meter.start(for: AudioPlayerTarget(bundleID: "com.apple.Music"))   // another player while locked
        #expect(backend.stops == 1)                                    // the old player's tap goes
        #expect(backend.starts == 1)                                   // the new one waits for the unlock
        #expect(!meter.isTapping)
        backend.send(.screenUnlocked)
        #expect(backend.starts == 2)
        #expect(backend.live?.processes == [9])
        hearSignal()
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

    /// A process-list change, read after `processSettleSeconds`.
    func processesChange() {
        backend.send(.processesChanged)
        scheduler.advance(by: AudioLevelMeter.processSettleSeconds)
    }

    @Test func tearsDownWhenThePlayerQuitsAndResumesWhenItReturns() {
        goLive()
        backend.running["com.spotify.client"] = nil
        processesChange()
        expectIdle()
        #expect(meter.state == .unavailable(.playerNotFound))
        backend.running["com.spotify.client"] = [77]
        processesChange()
        #expect(backend.live?.processes == [77])
        hearSignal()
    }

    @Test func unrelatedProcessChangesDoNotRestart() {
        goLive()
        backend.running["com.apple.Music"] = [9]
        processesChange()
        #expect(backend.starts == 1)
        backend.running["com.spotify.client"] = [41, 42, 43]         // a new helper, playing
        processesChange()
        #expect(backend.starts == 2)
        #expect(backend.live?.processes == [41, 42, 43])
    }

    /// Review of #132: a helper that only appears (no output) never rebuilds the tap; a tapped
    /// process that goes, or a new one that plays, does. A burst of changes is read once.
    @Test func onlyAGoneOrANewPlayingProcessRebuilds() {
        goLive()
        let lookups = backend.processLookups
        backend.silent = [43]
        backend.running["com.spotify.client"] = [41, 42, 43]
        for _ in 0..<20 { backend.send(.processesChanged) }             // a burst within the settle time
        #expect(backend.processLookups == lookups)                     // nothing read yet
        scheduler.advance(by: AudioLevelMeter.processSettleSeconds)
        #expect(backend.processLookups == lookups + 1)                 // read once
        #expect(backend.starts == 1)                                   // a silent helper: no rebuild
        backend.running["com.spotify.client"] = [41, 42]               // it leaves again
        processesChange()
        #expect(backend.starts == 1)
        backend.running["com.spotify.client"] = [41, 42, 43]
        backend.silent = []                                            // now it plays
        processesChange()
        #expect(backend.starts == 2)
        #expect(backend.live?.processes == [41, 42, 43])
        backend.running["com.spotify.client"] = [42, 43]               // a tapped process is gone
        processesChange()
        #expect(backend.starts == 3)
        #expect(backend.activeTaps == 1)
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
        meter.stop()                                                    // a transient face: same play
        meter.start(for: spotify)
        #expect(backend.starts == 1)
        meter.stop()                                                    // the next play
        passGracePeriod()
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

    @Test func theScreenSaverPausesAndItsEndResumes() {
        goLive()
        backend.send(.screenSaverStarted)
        expectPaused()
        backend.send(.screenSaverStopped)
        #expect(meter.isTicking)
        #expect(backend.starts == 1)
        hearSignal()
    }

    // MARK: Budget

    @Test func idleAfterTeardownStaysAtZero() {
        goLive()
        meter.stop()
        passGracePeriod()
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

    // MARK: Freeze hunt, finding 1

    /// (e) A Core Audio failure retries later, each wait twice the last, a bounded number of
    /// times, and never in a loop; a transient face does not reset the backoff.
    @Test func aFailingCoreAudioBacksOffAndNeverSpins() {
        backend.failEveryStart = AudioTapError(.coreAudio(-50))
        goLive()
        #expect(backend.starts == 1)
        #expect(meter.state == .unavailable(.coreAudio(-50)))
        meter.stop()                                                   // a volume key: same play
        meter.start(for: spotify)
        #expect(backend.starts == 1)                                   // no retry from a key press
        scheduler.advance(by: AudioLevelMeter.retryBaseSeconds - 0.1)
        #expect(backend.starts == 1)
        scheduler.advance(by: 0.1)
        #expect(backend.starts == 2)
        scheduler.advance(by: 3600)
        #expect(backend.starts == 1 + AudioLevelMeter.maxRetries)      // bounded
        #expect(scheduler.requested.filter { $0 != AudioLevelMeter.teardownGraceSeconds } == [2, 4, 8, 16, 32])
        #expect(scheduler.pending == 0)
        #expect(meter.state == .unavailable(.coreAudio(-50)))
        expectIdle()
        backend.failEveryStart = nil
        backend.send(.defaultOutputChanged)                            // a new device tries afresh
        #expect(backend.starts == 2 + AudioLevelMeter.maxRetries)
        hearSignal()
    }

    /// (d) Many rebuild asks while a tap is being made coalesce into one more tap.
    @Test func rapidTriggersDuringABuildCoalesceIntoOneRebuild() {
        let manual = ManualTapWorker()
        let ticker = self.ticker
        let meter = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) },
                                    scheduler: scheduler, worker: manual.worker)
        settings.set(.islandAudioCapturePermission, .granted)
        settings.set(.islandLiveMusicWaveform, true)
        meter.setIslandVisible(true)
        meter.start(for: spotify)
        #expect(meter.isBuilding)
        #expect(backend.starts == 0)                                   // queued off the main thread
        for _ in 0..<10 {
            backend.send(.defaultOutputChanged)
            backend.send(.processesChanged)
            meter.setIslandVisible(false)
            meter.setIslandVisible(true)
        }
        manual.drain()
        #expect(backend.starts == 2)                                   // the first tap, then one rebuild
        #expect(backend.stops == 1)
        #expect(backend.activeTaps == 1)
        #expect(meter.isTapping)
        #expect(!meter.isBuilding)

        // A burst of process-list changes with a real new helper: one read at a time, one rebuild.
        backend.running["com.spotify.client"] = [41, 42, 43]
        for _ in 0..<10 { backend.send(.processesChanged) }
        #expect(manual.pending == 0)                                   // gathered first
        scheduler.advance(by: AudioLevelMeter.processSettleSeconds)
        #expect(manual.pending == 1)                                   // then one read
        manual.drain()
        #expect(backend.starts == 3)
        #expect(backend.activeTaps == 1)
        #expect(backend.live?.processes == [41, 42, 43])

        // The same set again: no rebuild.
        for _ in 0..<10 { backend.send(.processesChanged) }
        scheduler.advance(by: AudioLevelMeter.processSettleSeconds)
        manual.drain()
        #expect(backend.starts == 3)
        meter.stop(immediately: true)
        manual.drain()
        #expect(backend.activeTaps == 0)
    }
}

/// (c) The main-thread watchdog: Core Audio that blocks for 2 s (a busy coreaudiod) never blocks
/// the main thread. Real dispatch queues, a fake backend, no audio hardware.
@MainActor @Suite struct AudioLevelMeterWatchdogTests {
    /// Waits until every job handed to `queue` so far has run and its result reached the main queue.
    func settle(_ queue: DispatchQueue) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { DispatchQueue.main.async { done.resume() } }
        }
    }

    @Test func aSlowCoreAudioNeverBlocksTheMainThread() async {
        let settings = InMemorySettings()
        settings.set(.islandAudioCapturePermission, .granted)
        settings.set(.islandLiveMusicWaveform, true)
        // The create blocks until the test lets it go, with no time cap: a busy coreaudiod, held
        // however long other suites keep the shared main thread while this one awaits.
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }                                        // never leave the queue blocked
        let backend = FakeTapBackend(startGate: gate, startBlockSeconds: nil)
        let ticker = FakeTicker()
        let queue = DispatchQueue(label: "dev.qalm.tests.levelmeter")
        let meter = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) },
                                    scheduler: ManualScheduler(), worker: .serial(queue))
        // Only this call's own time on main counts: an await below may also wait for other
        // suites' main-actor tests, which is not the meter blocking.
        let held = MainThreadWatchdog.measure {
            meter.setIslandVisible(true)
            meter.start(for: AudioPlayerTarget(bundleID: "com.spotify.client"))   // the tap blocks its queue
        }
        #expect(!held.isHang, "main was held: \(held)")
        #expect(meter.isBuilding)
        #expect(!meter.isTapping)
        // The create has entered and is still blocked: an explicit signal from the fake.
        await backend.createHasBlocked()
        #expect(backend.blockedCreates == 1)
        // A main-queue marker runs although the tap is still being made.
        await withCheckedContinuation { (marker: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { marker.resume() }
        }
        #expect(meter.isBuilding)
        #expect(backend.blockedCreates == 1)
        gate.signal()                                                  // coreaudiod answers
        await settle(queue)
        #expect(meter.isTapping)
        #expect(backend.starts == 1)
        meter.liveWaveformEnabled = false                              // stopping is off the main thread too
        await settle(queue)
        #expect(backend.stops == 1)
        #expect(backend.activeTaps == 0)
        #expect(backend.mainThreadCalls == 0)                         // every Core Audio call off main
    }

    /// H4 on a real queue: lock, displays off and the screen saver pause without any Core Audio
    /// call on main and resume on the same tap; a real sleep rebuilds once on wake, off main.
    @Test func sleepAndLockPauseWithoutCoreAudioOnMain() async throws {
        let settings = InMemorySettings()
        settings.set(.islandAudioCapturePermission, .granted)
        settings.set(.islandLiveMusicWaveform, true)
        let backend = FakeTapBackend()
        let ticker = FakeTicker()
        let queue = DispatchQueue(label: "dev.qalm.tests.levelmeter.h4")
        let meter = AudioLevelMeter(settings: settings, backend: backend, ticker: { ticker.make($0, $1) },
                                    scheduler: ManualScheduler(), worker: .serial(queue))
        meter.setIslandVisible(true)
        meter.start(for: AudioPlayerTarget(bundleID: "com.spotify.client"))
        await settle(queue)
        let session = try #require(backend.live)
        for (pause, resume) in [(AudioSystemEvent.screenLocked, AudioSystemEvent.screenUnlocked),
                                (.screensDidSleep, .screensDidWake), (.screenSaverStarted, .screenSaverStopped)] {
            backend.send(pause)
            await settle(queue)
            #expect(meter.isTapping && !meter.isTicking, "\(pause)")
            backend.send(resume)
            await settle(queue)
            #expect(meter.isTicking, "\(resume)")
        }
        #expect(backend.live === session)
        #expect(backend.starts == 1)
        #expect(backend.stops == 0)
        backend.send(.willSleep)
        await settle(queue)
        #expect(meter.isTapping && !meter.isTicking)
        #expect(backend.stops == 0)
        backend.send(.didWake)
        await settle(queue)
        #expect(session.stopped)
        #expect(backend.starts == 2)
        #expect(meter.isTapping && meter.isTicking)
        meter.stop(immediately: true)
        await settle(queue)
        #expect(backend.activeTaps == 0)
        #expect(backend.listenerCalls == 2)                            // one add, one remove, both off main
        #expect(backend.mainThreadCalls == 0)
    }
}
