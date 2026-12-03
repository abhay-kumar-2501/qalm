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
///   never asks at launch and never guesses. Turning the switch on is the user's consent: with no
///   verdict yet, the next tap (when music next shows) prompts. Otherwise, with no verdict it
///   shows `.needsPermission` and creates no tap until `requestPermission()` (the Allow button);
///   the first tap prompts. Real signal through the tap proves it granted; only exact silence for
///   `permissionVerdictSeconds` after asking means denied (the face then offers Settings).
@MainActor @Observable final class AudioLevelMeter {
    enum State: Equatable, Sendable {
        /// No music face, Island hidden, switch off, or the Mac asleep or locked.
        case off
        /// The user has not granted System Audio Recording yet: show the one-line why and an
        /// Allow button that calls `requestPermission()`. While `isAwaitingPermission`, the tap
        /// exists and the system prompt may be up.
        case needsPermission
        /// Asked, and the tap heard only silence: show "Allow in System Settings" and a retry.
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
    /// With permission granted before, this long without any signal tears the tap down.
    nonisolated static let noSignalSeconds: Double = 30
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

    /// True while a tap made by `requestPermission()` waits for its first signal.
    var isAwaitingPermission: Bool { state == .needsPermission && permissionRequested && isTapping }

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

    private enum Suspension: Hashable { case sleep, screensAsleep, locked }

    /// The app's meter: real Core Audio, a main-run-loop timer counted in `ActiveTimers`.
    convenience init(settings: any SettingsStoring) {
        self.init(settings: settings, backend: CoreAudioTapBackend(), ticker: AudioLevelMeter.timerTicker)
    }

    init(settings: any SettingsStoring, backend: any AudioTapBackend, ticker: @escaping AudioLevelTicker) {
        self.settings = settings
        self.backend = backend
        self.ticker = ticker
        self.enabled = settings.get(.islandLiveMusicWaveform)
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
        // On: the user's consent; asked lazily, when a tap is next needed (never at launch, and
        // never again by itself after a denial: that takes "Try again").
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
        if !permissionRequested, permission != .granted {
            teardown()
            setState(permission == .denied ? .denied : .needsPermission)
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
        tickToken = ticker(1 / Self.publishHz) { [weak self] in self?.tick() }
        setState(permission == .granted ? .live : .needsPermission)
    }

    private func handle(_ event: AudioSystemEvent) {
        switch event {
        case .willSleep: suspensions.insert(.sleep)
        case .didWake: suspensions.remove(.sleep)
        case .screensDidSleep: suspensions.insert(.screensAsleep)
        case .screensDidWake: suspensions.remove(.screensAsleep)
        case .screenLocked: suspensions.insert(.locked)
        case .screenUnlocked: suspensions.remove(.locked)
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
        if sink.hasHeardSignal {
            if settings.get(.islandAudioCapturePermission) != .granted {
                settings.set(.islandAudioCapturePermission, .granted)
            }
            permissionRequested = false
            setState(.live)
            return
        }
        silentTicks += 1
        let asked = settings.get(.islandAudioCapturePermission) != .granted
        let limit = asked ? Self.permissionVerdictSeconds : Self.noSignalSeconds
        guard Double(silentTicks) >= limit * Self.publishHz else { return }
        teardown()
        if asked {
            settings.set(.islandAudioCapturePermission, .denied)
            permissionRequested = false
            setState(.denied)
        } else {
            fail(.noSignal)
        }
    }

    private func fail(_ reason: AudioTapUnavailableReason) {
        failure = reason
        setState(.unavailable(reason))
    }

    /// Ends the tap and its tick; the system listeners stay.
    private func teardown() {
        tickToken?.cancel()
        tickToken = nil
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
