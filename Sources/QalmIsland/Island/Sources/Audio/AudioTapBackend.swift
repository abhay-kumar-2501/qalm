import CoreAudio
import Foundation
import QalmCore

/// The player whose sound the waveform follows: the app of a `media.nowPlaying.<bundle id>`
/// activity, optionally narrowed by a process ID. Its helper processes count too
/// (`com.google.Chrome.helper` plays for `com.google.Chrome`, as in `IslandMediaSource`).
struct AudioPlayerTarget: Hashable, Sendable {
    let bundleID: String
    let pid: pid_t?

    init(bundleID: String, pid: pid_t? = nil) {
        self.bundleID = bundleID
        self.pid = pid
    }
}

/// Why there is no live waveform although everything else allows one.
enum AudioTapUnavailableReason: Equatable, Sendable {
    /// No audio process belongs to the player (it quit, or has not opened its output yet).
    case playerNotFound
    /// The tap's stream is not 32-bit float PCM.
    case unsupportedFormat
    /// A granted tap hears no signal (yet, or for `AudioLevelMeter.liveFallbackSeconds`): the
    /// ambient animation shows. The tap stays; after `AudioLevelMeter.noSignalSeconds` its tick
    /// slows to `AudioLevelMeter.quietHz`, and the first signal brings live levels back.
    case noSignal
    /// A Core Audio call failed with this status.
    case coreAudio(OSStatus)
}

struct AudioTapError: Error, Equatable, Sendable {
    let reason: AudioTapUnavailableReason
    init(_ reason: AudioTapUnavailableReason) { self.reason = reason }
}

/// System changes that end or rebuild a tap.
enum AudioSystemEvent: Equatable, Sendable {
    case willSleep, didWake
    case screensDidSleep, screensDidWake
    case screenLocked, screenUnlocked
    /// The screen saver started or stopped (it may run without locking).
    case screenSaverStarted, screenSaverStopped
    /// The default output device changed: the aggregate device is rebuilt on the new one.
    case defaultOutputChanged
    /// Core Audio's process list changed: the player may have quit or gained a helper.
    case processesChanged
}

/// A running tap. Made and stopped only on the meter's worker queue (`AudioTapWorker`), never on
/// the main thread. `stop()` ends it synchronously there (IO stopped, aggregate device and tap
/// destroyed) and is harmless to call twice.
protocol AudioTapSession: AnyObject, Sendable {
    /// Where the realtime callback leaves its levels (read on the main actor, lock-free).
    var sink: AudioLevelSink { get }
    func stop()
}

/// The seam over Core Audio: `CoreAudioTapBackend` in the app, a fake in tests.
///
/// Every Core Audio call can block for a long time while coreaudiod is busy, so the meter makes
/// them only on its serial worker queue, never on the main thread.
protocol AudioTapBackend: AnyObject, Sendable {
    /// Core Audio process objects of `target` and its helpers, now. Empty when none. Worker queue.
    func processes(for target: AudioPlayerTarget) -> [AudioObjectID]
    /// Those of `processes` that are playing to an output device now. Worker queue.
    func runningOutput(_ processes: [AudioObjectID]) -> Set<AudioObjectID>
    /// Creates a non-muting process tap on `processes`, a private aggregate device and an IOProc,
    /// and starts IO. The first call ever prompts for System Audio Recording. Worker queue.
    func startTap(processes: [AudioObjectID]) throws -> any AudioTapSession
    /// Listens for sleep, lock, output-device and process-list changes until the token is
    /// cancelled. Called on main; the Core Audio listeners are added and removed through
    /// `worker`, off main. `handler` runs on main.
    @MainActor func observeSystem(on worker: AudioTapWorker,
                                  _ handler: @escaping @MainActor @Sendable (AudioSystemEvent) -> Void) -> ObservationToken
}

/// Where the meter runs its Core Audio work: one serial queue off the main thread, so creating,
/// starting, stopping and destroying a tap stay in order and never block the main thread. The
/// main actor never waits for a job: results come back through `deliver`.
struct AudioTapWorker: Sendable {
    /// Runs `job` off the main thread, after every job handed in before it.
    let run: @Sendable (_ job: @escaping @Sendable () -> Void) -> Void
    /// Hands `body` back to the main actor.
    let deliver: @Sendable (_ body: @escaping @MainActor @Sendable () -> Void) -> Void

    /// Jobs on `queue`; results on the main queue.
    static func serial(_ queue: DispatchQueue) -> AudioTapWorker {
        AudioTapWorker(run: { job in queue.async(execute: job) },
                       deliver: { body in DispatchQueue.main.async { MainActor.assumeIsolated { body() } } })
    }

    /// The app's worker: one utility queue for the meter's whole life.
    static let live = serial(DispatchQueue(label: "dev.qalm.levelmeter", qos: .utility))
}

/// What qalm knows about the System Audio Recording permission. macOS has no public way to ask,
/// so this is what qalm has seen: never asked, heard real signal through a tap (granted), or
/// heard only silence for `AudioLevelMeter.permissionVerdictSeconds` after asking (denied).
enum AudioCapturePermission: String, Codable, Sendable, CaseIterable {
    case undetermined, granted, denied
}

extension SettingKey where Value == Bool {
    /// `island.liveMusicWaveform`, default off: the music face's waveform follows the player's
    /// real sound levels (needs System Audio Recording). Off, it is an ambient animation.
    static var islandLiveMusicWaveform: SettingKey<Bool> { SettingKey("island.liveMusicWaveform", default: false) }
}

extension SettingKey where Value == AudioCapturePermission {
    /// `island.audioCapturePermission`: the last permission verdict, see `AudioCapturePermission`.
    static var islandAudioCapturePermission: SettingKey<AudioCapturePermission> {
        SettingKey("island.audioCapturePermission", default: .undetermined)
    }
}
