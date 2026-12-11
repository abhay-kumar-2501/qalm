import CoreAudio
import Foundation
import Observation
import QalmCore

/// Makes a repeating main-actor tick every `interval` seconds until the token is cancelled.
typealias AudioLevelTicker = @MainActor (_ interval: Double, _ tick: @escaping @MainActor () -> Void) -> ObservationToken

/// The live music waveform's levels (spec H "Music"): RMS and peak of the playing app's sound,
/// measured on device by a Core Audio process tap. Never records, buffers, stores or sends audio.
///
/// - One long-lived tap per play. A tap is made only while music shows on a visible Island
///   (`start(for:)` and `setIslandVisible(true)`), the "Show live music waveform" switch is on,
///   permission is granted (or the user just asked for it), the Mac is awake and unlocked, and
///   the player has an audio process.
/// - Making and removing a tap is costly for the whole Mac: every create or destroy of the tap's
///   private aggregate device makes coreaudiod tell every audio app that the device list changed.
///   So the tap outlives interruptions. A transient face on top of the music (a volume key, a
///   brightness change), a full-screen Space, a hidden Island, sleep, lock, displays off and the
///   screen saver only pause the 30 Hz tick; unlock resumes it on the same tap. Waking from a
///   real sleep rebuilds once, off main: the HAL may not restart IO on the old aggregate device.
///   `stop()` keeps the tap for `teardownGraceSeconds` and `start(for:)` with the same player
///   takes it back. The tap is removed only when the music stays gone that long, or at once when
///   the switch goes off, the Island stops (`stop(immediately: true)`), the player or the output
///   device changes, or a tapped process is gone or a new one plays to an output (process-list
///   changes are gathered for `processSettleSeconds` first).
/// - Every Core Audio create, start, stop and destroy runs on one serial worker queue off the main
///   thread (`AudioTapWorker`). The main actor never waits for it. A rebuild asked for while one
///   is in flight coalesces into at most one more. A failure retries with backoff
///   (`retryBaseSeconds`, doubling, at most `maxRetries` times), never in a loop.
/// - Idle (no play, or the switch off) there is no tap, no timer and no Core Audio call. The system
///   listeners (sleep, lock, output device, process list) exist only during a play, so a sleeping
///   or locked Mac pauses and resumes the tick. No tap is made while asleep or locked.
/// - While a tap runs, the waveform shows and the Mac is awake and unlocked, one 30 Hz main-actor
///   tick copies the sink's levels into `levels`.
/// - Permission: macOS has no public way to read the System Audio Recording state, so the meter
///   never guesses. The switch being on is the user's consent: with no verdict yet, the tap made
///   when music next shows prompts (never at launch itself, and never with the switch off). Real
///   signal through the tap proves it granted (stored). Exact silence for
///   `permissionVerdictSeconds` before any signal is only a soft "no live levels yet": nothing is
///   stored, the face offers Settings and Try again, and the next play tries again.
/// - Granted but silent for `noSignalSeconds` (a pause with the player's output running): the
///   tap stays and the tick slows to `quietHz`; the first signal brings live levels back.
/// - A granted tap is `.unavailable(.noSignal)` (the ambient animation) until it hears signal, and
///   falls back to it after `liveFallbackSeconds` of exact silence while live.
@MainActor @Observable final class AudioLevelMeter {
    enum State: Equatable, Sendable {
        /// No music face, or the switch off.
        case off
        /// The user has not granted System Audio Recording yet: show the one-line why and an
        /// Allow button that calls `requestPermission()`. While `isAwaitingPermission`, the tap
        /// exists and the system prompt may be up.
        case needsPermission
        /// Asked, and the tap heard only silence (likely not allowed; nothing is stored): show
        /// "Allow in System Settings" and a retry. The next play tries again.
        case denied
        /// Levels are flowing.
        case live
        /// Everything allows a waveform but there is none; fall back to the ambient animation.
        case unavailable(AudioTapUnavailableReason)
    }

    /// Publish rate of `levels` while live.
    nonisolated static let publishHz: Double = 30
    /// After `requestPermission()`, this long without any signal means the permission was denied
    /// (the system prompt may stay up a while, so it is generous).
    nonisolated static let permissionVerdictSeconds: Double = 60
    /// While live, this long of exact silence (permission revoked, or the tap returns zeros while
    /// the player's output runs) falls back to the ambient animation; the tick stays at 30 Hz.
    nonisolated static let liveFallbackSeconds: Double = 2
    /// With permission granted before, this long without any signal slows the tick to `quietHz`.
    nonisolated static let noSignalSeconds: Double = 30
    /// The tick while a granted tap hears silence: enough to notice the music coming back.
    nonisolated static let quietHz: Double = 2
    /// How long the tap outlives the music face. Longer than any transient face, so a key press
    /// or a Space switch while music plays never rebuilds the tap.
    nonisolated static let teardownGraceSeconds: Double = 10
    /// The first retry after a Core Audio failure; each next one waits twice as long, up to
    /// `retryMaxSeconds`.
    nonisolated static let retryBaseSeconds: Double = 2
    nonisolated static let retryMaxSeconds: Double = 60
    /// Retries after a Core Audio failure; then the meter waits for a new play or output device.
    nonisolated static let maxRetries = 5
    /// Process-list changes within this long are read once, together.
    nonisolated static let processSettleSeconds: Double = 1
    /// System Settings > Privacy & Security > Screen & System Audio Recording.
    nonisolated static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    private(set) var state: State = .off
    /// Smoothed levels, updated at `publishHz` while live and `.silent` otherwise. Only the
    /// waveform view should read it, so the 30 Hz updates invalidate nothing else.
    private(set) var levels: AudioLevels = .silent
    /// The player music shows for, between `start(for:)` and `stop()`.
    private(set) var target: AudioPlayerTarget?
    private(set) var islandVisible = false

    /// The "Show live music waveform" switch (`island.liveMusicWaveform`), for a Settings toggle.
    var liveWaveformEnabled: Bool {
        get { enabled }
        set { settings.set(.islandLiveMusicWaveform, newValue) }
    }

    /// True while a tap made without a verdict yet waits for its first signal (the system prompt may be up).
    var isAwaitingPermission: Bool { state == .needsPermission && isTapping }

    private var enabled: Bool

    private let settings: any SettingsStoring
    private let backend: any AudioTapBackend
    private let ticker: AudioLevelTicker
    private let scheduler: any OneShotScheduling
    private let worker: AudioTapWorker
    @ObservationIgnored private var settingToken: ObservationToken?
    @ObservationIgnored private var systemToken: ObservationToken?
    @ObservationIgnored private var tickToken: ObservationToken?
    @ObservationIgnored private var session: (any AudioTapSession)?
    @ObservationIgnored private var tapped: Set<AudioObjectID> = []
    @ObservationIgnored private var silentTicks = 0
    @ObservationIgnored private var suspensions: Set<Suspension> = []
    @ObservationIgnored private var failure: AudioTapUnavailableReason?
    @ObservationIgnored private var permissionRequested = false
    /// The last tap made without a verdict heard only silence: no tap until the next play or Try again.
    @ObservationIgnored private var softDenied = false
    /// The tick runs at `quietHz` (granted, silent).
    @ObservationIgnored private var quiet = false
    /// The player of the current play: set while music shows, kept through the grace period.
    /// The tap, a build in flight, a failure and its retries all belong to it.
    @ObservationIgnored private var playTarget: AudioPlayerTarget?
    /// A tap is being made on the worker queue.
    @ObservationIgnored private var building = false
    /// The player's process set is being read on the worker queue.
    @ObservationIgnored private var checking = false
    /// The process list changed while a build or a read was in flight: read once more after it.
    @ObservationIgnored private var recheck = false
    /// Bumped on every teardown: a worker result from an older generation is stale.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var graceToken: ObservationToken?
    @ObservationIgnored private var retryToken: ObservationToken?
    @ObservationIgnored private var retries = 0
    /// A process-list read waits out `processSettleSeconds`.
    @ObservationIgnored private var processToken: ObservationToken?

    private enum Suspension: Hashable { case sleep, screensAsleep, locked, screenSaver }

    /// The app's meter: real Core Audio on its own worker queue, a main-run-loop timer counted in
    /// `ActiveTimers`, run-loop one-shots for the grace period and retries.
    convenience init(settings: any SettingsStoring) {
        self.init(settings: settings, backend: CoreAudioTapBackend(), ticker: AudioLevelMeter.timerTicker,
                  scheduler: RunLoopScheduler(), worker: .live)
    }

    init(settings: any SettingsStoring, backend: any AudioTapBackend, ticker: @escaping AudioLevelTicker,
         scheduler: any OneShotScheduling, worker: AudioTapWorker) {
        self.settings = settings
        self.backend = backend
        self.ticker = ticker
        self.scheduler = scheduler
        self.worker = worker
        self.enabled = settings.get(.islandLiveMusicWaveform)
        // Relaunched with the switch on and no verdict yet: the switch is the consent, so the tap
        // made when music next plays asks (nothing happens before that).
        permissionRequested = enabled && settings.get(.islandAudioCapturePermission) == .undetermined
        settingToken = settings.observe(.islandLiveMusicWaveform) { [weak self] on in self?.switchChanged(on) }
    }

    /// A repeating `ActiveTimers` timer with 25% tolerance.
    static func timerTicker(_ interval: Double, _ tick: @escaping @MainActor () -> Void) -> ObservationToken {
        let timer = ActiveTimers.schedule(interval: interval, tolerance: interval * 0.25, tick)
        nonisolated(unsafe) let unsafeTimer = timer
        return ObservationToken { performOnMain { ActiveTimers.invalidate(unsafeTimer) } }
    }

    // MARK: Inputs

    /// Music plays for `target`. The same player within the grace period keeps its tap; a
    /// different player gets a new one.
    func start(for target: AudioPlayerTarget) {
        guard target != self.target else { return }
        self.target = target
        evaluate()
    }

    /// The music face is gone. The waveform pauses at once; the tap goes only if music does not
    /// come back within `teardownGraceSeconds`, or at once with `immediately` (the Island stops).
    /// Either way the tap is destroyed on the worker queue, never on the main thread.
    func stop(immediately: Bool = false) {
        guard target != nil || (immediately && playTarget != nil) else { return }
        target = nil
        if immediately { endPlay() }
        evaluate()
    }

    /// The waveform is on screen (the music face shows on a visible Island). Hidden, the tick
    /// pauses and the tap stays; no tap is ever made for a hidden Island.
    func setIslandVisible(_ visible: Bool) {
        guard visible != islandVisible else { return }
        islandVisible = visible
        evaluate()
    }

    /// The user agreed to try (the Allow button of the one-line why, or Try again after a
    /// denial): creates the tap, which prompts the first time. Ignored in any other state.
    func requestPermission() {
        guard state == .needsPermission || state == .denied, !isTapping, !building else { return }
        permissionRequested = true
        softDenied = false
        failure = nil
        evaluate()
    }

    // MARK: Introspection (tests, Diagnostics)

    var isTapping: Bool { session != nil }
    var isObservingSystem: Bool { systemToken != nil }
    var isTicking: Bool { tickToken != nil }
    /// A tap is being made off the main thread.
    var isBuilding: Bool { building }
    /// The music face is gone and the tap waits out the grace period.
    var isTeardownPending: Bool { graceToken != nil }

    // MARK: State machine

    private func switchChanged(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        softDenied = false
        // On: the user's consent; asked lazily, when a tap is next needed (never again by itself
        // after a stored denial from an earlier version: that takes "Try again").
        permissionRequested = on && settings.get(.islandAudioCapturePermission) == .undetermined
        evaluate()
    }

    private func evaluate() {
        guard enabled, target != nil || playTarget != nil else {
            shutDown()
            return
        }
        guard let target else {
            // The music face is gone, maybe only for a moment (a volume key's face on top): the
            // waveform pauses now and the tap stays for the grace period.
            pauseTicking()
            scheduleGraceTeardown()
            setState(.off)
            return
        }
        cancelGraceTeardown()
        if let playTarget, playTarget != target { endPlay() }          // another player: a new play
        guard islandVisible || playTarget != nil else {
            // Nothing is ever made for a hidden Island.
            shutDown()
            return
        }
        playTarget = target
        if systemToken == nil {
            systemToken = backend.observeSystem(on: worker) { [weak self] event in self?.handle(event) }
        }
        guard suspensions.isEmpty else {
            // Asleep, locked, displays off or the screen saver: pause, keep the tap (music may play
            // on under the lock screen), make none. Wake or unlock resumes the tick in place.
            pauseTicking()
            return
        }
        let permission = settings.get(.islandAudioCapturePermission)
        // With the switch on, no verdict yet means ask (the tap prompts); only a soft denial for
        // this play, or a denial stored by an earlier version, waits for Try again.
        if softDenied || (permission == .denied && !permissionRequested) {
            teardown()
            setState(.denied)
            return
        }
        if session != nil {
            syncTicking()
            return
        }
        guard !building else { return }                                // its result re-evaluates
        if let failure {
            setState(.unavailable(failure))
            return
        }
        guard islandVisible else { return }
        build(target)
    }

    /// Makes the tap on the worker queue; the main actor goes on at once and hears back in `built`.
    private func build(_ target: AudioPlayerTarget) {
        building = true
        let generation = self.generation
        let backend = backend, worker = worker
        worker.run {
            let result: Result<BuiltAudioTap, AudioTapError>
            let processes = backend.processes(for: target)
            if processes.isEmpty {
                result = .failure(AudioTapError(.playerNotFound))
            } else {
                do {
                    result = .success(BuiltAudioTap(session: try backend.startTap(processes: processes), processes: processes))
                } catch {
                    result = .failure((error as? AudioTapError) ?? AudioTapError(.coreAudio(-1)))
                }
            }
            worker.deliver { [weak self] in
                guard let self else {
                    if case .success(let tap) = result { worker.run { tap.session.stop() } }
                    return
                }
                self.built(result, generation: generation)
            }
        }
    }

    private func built(_ result: Result<BuiltAudioTap, AudioTapError>, generation: Int) {
        building = false
        guard generation == self.generation else {
            // Torn down or asked to rebuild while it was being made: retire it and follow the
            // latest inputs. However many asks came in meanwhile, this makes at most one new tap.
            if case .success(let tap) = result { retire(tap.session) }
            evaluate()
            return
        }
        switch result {
        case .success(let tap):
            session = tap.session
            tapped = Set(tap.processes)
            retries = 0
            silentTicks = 0
            quiet = false
            syncTicking()
            if target == nil {
                setState(.off)
            } else {
                // Never live before this tap has heard signal: a revoked permission or a silent
                // tap gives exact zeros, and claiming live would hold the bars flat.
                let granted = settings.get(.islandAudioCapturePermission) == .granted
                setState(granted ? .unavailable(.noSignal) : .needsPermission)
            }
            if recheck {
                recheck = false
                checkProcesses()
            }
        case .failure(let error):
            recheck = false
            fail(error.reason)
        }
    }

    private func handle(_ event: AudioSystemEvent) {
        let wasSuspended = !suspensions.isEmpty
        defer {
            // Time asleep, locked or with the displays off never counts toward a verdict: the
            // silence window starts afresh on resume.
            if wasSuspended, suspensions.isEmpty { silentTicks = 0 }
        }
        switch event {
        case .willSleep: suspensions.insert(.sleep)
        case .didWake:
            // After a real sleep the HAL may not restart IO on the old aggregate device, which
            // would leave the waveform silent for good: rebuild once, off main, when it resumes.
            if suspensions.remove(.sleep) != nil, session != nil || building { teardown() }
        case .screensDidSleep: suspensions.insert(.screensAsleep)
        case .screensDidWake: suspensions.remove(.screensAsleep)
        case .screenLocked: suspensions.insert(.locked)
        case .screenUnlocked: suspensions.remove(.locked)
        case .screenSaverStarted: suspensions.insert(.screenSaver)
        case .screenSaverStopped: suspensions.remove(.screenSaver)
        case .defaultOutputChanged:
            // The aggregate device is clocked by the old output: rebuild on the new one (a new
            // device also earns a fresh set of retries).
            guard session != nil || building || failure != nil else { return }
            failure = nil
            retries = 0
            retryToken?.cancel()
            retryToken = nil
            teardown()
        case .processesChanged:
            // Browsers and Electron apps start and end helpers all the time: changes are gathered
            // for `processSettleSeconds` and then read once.
            guard playTarget != nil, processToken == nil else { return }
            processToken = scheduler.schedule(after: Self.processSettleSeconds) { [weak self] in
                self?.processesSettled()
            }
            return
        }
        evaluate()
    }

    private func processesSettled() {
        processToken = nil
        if session != nil || building {
            checkProcesses()
        } else if failure == .playerNotFound {
            failure = nil
            evaluate()
        }
    }

    /// Reads the player's process set on the worker queue and rebuilds only if a tapped process
    /// is gone or a new one is playing to an output (a helper that only appears does not count).
    /// One read at a time; changes meanwhile make one more read after it.
    private func checkProcesses() {
        guard !checking, !building else {
            recheck = true
            return
        }
        guard let playTarget, session != nil else { return }
        checking = true
        let generation = self.generation
        let tapped = self.tapped
        let backend = backend, worker = worker
        worker.run {
            let now = backend.processes(for: playTarget)
            let added = now.filter { !tapped.contains($0) }
            let gone = !tapped.isSubset(of: now)
            let rebuild = gone || (!added.isEmpty && !backend.runningOutput(added).isEmpty)
            worker.deliver { [weak self] in self?.processesChecked(now, rebuild: rebuild, generation: generation) }
        }
    }

    private func processesChecked(_ now: [AudioObjectID], rebuild: Bool, generation: Int) {
        checking = false
        if generation == self.generation, session != nil, rebuild {
            teardown()
            if now.isEmpty {
                fail(.playerNotFound)
            } else {
                evaluate()
            }
            return
        }
        if recheck {
            recheck = false
            checkProcesses()
        }
    }

    private func tick() {
        guard let session else { return }
        let sink = session.sink
        let now = sink.levels
        if now != levels { levels = now }
        let granted = settings.get(.islandAudioCapturePermission) == .granted
        if granted ? sink.hasRecentSignal : sink.hasHeardSignal {
            if !granted { settings.set(.islandAudioCapturePermission, .granted) }
            permissionRequested = false
            silentTicks = 0
            if quiet { startTicking(quiet: false) }
            setState(.live)
            return
        }
        guard !quiet else { return }
        silentTicks += 1
        if granted, state == .live, Double(silentTicks) >= Self.liveFallbackSeconds * Self.publishHz {
            // Silent while "live": the ambient animation, the tick still at 30 Hz.
            setState(.unavailable(.noSignal))
        }
        let limit = granted ? Self.noSignalSeconds : Self.permissionVerdictSeconds
        guard Double(silentTicks) >= limit * Self.publishHz else { return }
        if granted {
            // A pause with the output running: keep the tap, tick slowly, come back on signal.
            startTicking(quiet: true)
            setState(.unavailable(.noSignal))
        } else {
            // Likely not allowed, but silence proves nothing: store nothing, try on the next play.
            teardown()
            permissionRequested = false
            softDenied = true
            setState(.denied)
        }
    }

    /// The tick runs exactly while a tap exists, the waveform shows and the Mac is awake and unlocked.
    private func syncTicking() {
        if islandVisible, session != nil, suspensions.isEmpty {
            if tickToken == nil { startTicking(quiet: quiet) }
        } else {
            pauseTicking()
        }
    }

    private func startTicking(quiet: Bool) {
        tickToken?.cancel()
        self.quiet = quiet
        tickToken = ticker(1 / (quiet ? Self.quietHz : Self.publishHz)) { [weak self] in self?.tick() }
    }

    private func pauseTicking() {
        tickToken?.cancel()
        tickToken = nil
    }

    private func fail(_ reason: AudioTapUnavailableReason) {
        failure = reason
        setState(target == nil ? .off : .unavailable(reason))
        // A Core Audio error may pass (coreaudiod busy, a device settling): try again later, each
        // time waiting twice as long, a bounded number of times. Other reasons wait for an event.
        retryToken?.cancel()
        retryToken = nil
        guard case .coreAudio = reason, retries < Self.maxRetries else { return }
        let delay = min(Self.retryBaseSeconds * pow(2, Double(retries)), Self.retryMaxSeconds)
        retries += 1
        retryToken = scheduler.schedule(after: delay) { [weak self] in self?.retry() }
    }

    private func retry() {
        retryToken = nil
        guard case .coreAudio = failure else { return }
        failure = nil
        evaluate()
    }

    private func scheduleGraceTeardown() {
        guard graceToken == nil else { return }
        graceToken = scheduler.schedule(after: Self.teardownGraceSeconds) { [weak self] in
            guard let self else { return }
            self.graceToken = nil
            self.endPlay()
            self.evaluate()
        }
    }

    private func cancelGraceTeardown() {
        graceToken?.cancel()
        graceToken = nil
    }

    /// Ends the tap and its tick; the play, its listeners and its failure stay. The session is
    /// stopped on the worker queue, after any build still in flight.
    private func teardown() {
        generation += 1
        pauseTicking()
        quiet = false
        if let session { retire(session) }
        session = nil
        tapped = []
        silentTicks = 0
        if levels != .silent { levels = .silent }
    }

    private func retire(_ session: any AudioTapSession) {
        worker.run { session.stop() }
    }

    /// Ends the play: no tap, no pending grace or retry; the next `start(for:)` is a new play.
    private func endPlay() {
        teardown()
        cancelGraceTeardown()
        retryToken?.cancel()
        retryToken = nil
        playTarget = nil
        failure = nil
        softDenied = false
        retries = 0
        recheck = false
        processToken?.cancel()
        processToken = nil
    }

    /// Back to idle: no tap, no tick, no listeners.
    private func shutDown() {
        endPlay()
        systemToken?.cancel()
        systemToken = nil
        suspensions = []
        setState(.off)
    }

    private func setState(_ new: State) {
        if state != new { state = new }
    }
}

/// A tap made on the worker queue, handed to the main actor.
private struct BuiltAudioTap: Sendable {
    let session: any AudioTapSession
    let processes: [AudioObjectID]
}
