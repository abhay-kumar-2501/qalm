import CoreAudio
import Foundation
import Observation
import QalmCore

/// Makes a repeating main-actor tick every `interval` seconds until the token is cancelled.
typealias AudioLevelTicker = @MainActor (_ interval: Double, _ tick: @escaping @MainActor () -> Void) -> ObservationToken

/// The live music waveform's levels (spec H "Music"): RMS and peak of the playing app's sound,
/// measured on device by a Core Audio process tap. Never records, buffers, stores or sends audio.
///
/// - A tap exists only while all of these hold: music shows (`start(for:)` without `stop()`),
///   the Island is visible (`setIslandVisible(true)`), the "Live music waveform" switch is on,
///   permission is granted (or the user just asked for it), the Mac is awake and unlocked, and
///   the player has an audio process. Any of them going false tears the tap down synchronously,
///   inside the call or event that changed it.
/// - Idle (any condition false) there is no tap, no timer and no Core Audio call. The system
///   listeners (sleep, lock, output device, process list) exist only while music shows on a
///   visible Island with the switch on, so a sleeping or locked Mac can resume the tap.
/// - While a tap runs, one 30 Hz main-actor tick copies the sink's levels into `levels`.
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
        /// No music face, Island hidden, switch off, or the Mac asleep or locked.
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
    /// System Settings > Privacy & Security > Screen & System Audio Recording.
    nonisolated static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    private(set) var state: State = .off
    /// Smoothed levels, updated at `publishHz` while live and `.silent` otherwise. Only the
    /// waveform view should read it, so the 30 Hz updates invalidate nothing else.
    private(set) var levels: AudioLevels = .silent
    /// The player music shows for, between `start(for:)` and `stop()`.
    private(set) var target: AudioPlayerTarget?
    private(set) var islandVisible = false

    /// The "Live music waveform" switch (`island.liveMusicWaveform`), for a Settings toggle.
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

    private enum Suspension: Hashable { case sleep, screensAsleep, locked, screenSaver }

    /// The app's meter: real Core Audio, a main-run-loop timer counted in `ActiveTimers`.
    convenience init(settings: any SettingsStoring) {
        self.init(settings: settings, backend: CoreAudioTapBackend(), ticker: AudioLevelMeter.timerTicker)
    }

    init(settings: any SettingsStoring, backend: any AudioTapBackend, ticker: @escaping AudioLevelTicker) {
        self.settings = settings
        self.backend = backend
        self.ticker = ticker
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

    /// The music face shows `target`. A different player rebuilds the tap.
    func start(for target: AudioPlayerTarget) {
        guard target != self.target else { return }
        teardown()
        failure = nil
        softDenied = false                                   // a new play tries again
        self.target = target
        evaluate()
    }

    /// The music face is gone.
    func stop() {
        guard target != nil else { return }
        target = nil
        evaluate()
    }

    /// The Island's windows are on screen (and not hidden for full screen or by the user).
    func setIslandVisible(_ visible: Bool) {
        guard visible != islandVisible else { return }
        islandVisible = visible
        evaluate()
    }

    /// The user agreed to try (the Allow button of the one-line why, or Try again after a
    /// denial): creates the tap, which prompts the first time. Ignored in any other state.
    func requestPermission() {
        guard state == .needsPermission || state == .denied, !isTapping else { return }
        permissionRequested = true
        softDenied = false
        failure = nil
        evaluate()
    }

    // MARK: Introspection (tests, Diagnostics)

    var isTapping: Bool { session != nil }
    var isObservingSystem: Bool { systemToken != nil }
    var isTicking: Bool { tickToken != nil }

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

    private var wanted: Bool { target != nil && islandVisible && enabled }

    private func evaluate() {
        guard wanted, let target else {
            shutDown()
            return
        }
        if systemToken == nil {
            systemToken = backend.observeSystem { [weak self] event in self?.handle(event) }
        }
        guard suspensions.isEmpty else {
            teardown()
            setState(.off)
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
        guard session == nil else { return }
        if let failure {
            setState(.unavailable(failure))
            return
        }
        let processes = backend.processes(for: target)
        guard !processes.isEmpty else {
            fail(.playerNotFound)
            return
        }
        do {
            session = try backend.startTap(processes: processes)
        } catch {
            fail((error as? AudioTapError)?.reason ?? .coreAudio(-1))
            return
        }
        tapped = Set(processes)
        silentTicks = 0
        startTicking(quiet: false)
        // Never live before this tap has heard signal: a revoked permission or a silent tap gives
        // exact zeros, and claiming live would hold the bars flat. Ambient until the first signal.
        setState(permission == .granted ? .unavailable(.noSignal) : .needsPermission)
    }

    private func handle(_ event: AudioSystemEvent) {
        switch event {
        case .willSleep: suspensions.insert(.sleep)
        case .didWake: suspensions.remove(.sleep)
        case .screensDidSleep: suspensions.insert(.screensAsleep)
        case .screensDidWake: suspensions.remove(.screensAsleep)
        case .screenLocked: suspensions.insert(.locked)
        case .screenUnlocked: suspensions.remove(.locked)
        case .screenSaverStarted: suspensions.insert(.screenSaver)
        case .screenSaverStopped: suspensions.remove(.screenSaver)
        case .defaultOutputChanged:
            // The aggregate device is clocked by the old output: rebuild on the new one.
            guard session != nil || failure != nil else { return }
            teardown()
            failure = nil
        case .processesChanged:
            guard let target else { return }
            if session != nil {
                let now = backend.processes(for: target)
                guard Set(now) != tapped else { return }
                teardown()
                if now.isEmpty {
                    fail(.playerNotFound)
                    return
                }
            } else if failure == .playerNotFound {
                failure = nil
            } else {
                return
            }
        }
        evaluate()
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

    private func startTicking(quiet: Bool) {
        tickToken?.cancel()
        self.quiet = quiet
        tickToken = ticker(1 / (quiet ? Self.quietHz : Self.publishHz)) { [weak self] in self?.tick() }
    }

    private func fail(_ reason: AudioTapUnavailableReason) {
        failure = reason
        setState(.unavailable(reason))
    }

    /// Ends the tap and its tick; the system listeners stay.
    private func teardown() {
        tickToken?.cancel()
        tickToken = nil
        quiet = false
        session?.stop()
        session = nil
        tapped = []
        silentTicks = 0
        if levels != .silent { levels = .silent }
    }

    /// Back to idle: no tap, no tick, no listeners.
    private func shutDown() {
        teardown()
        systemToken?.cancel()
        systemToken = nil
        suspensions = []
        failure = nil
        setState(.off)
    }

    private func setState(_ new: State) {
        if state != new { state = new }
    }
}
