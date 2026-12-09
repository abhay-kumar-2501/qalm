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
    /// The tap delivered only silence for `AudioLevelMeter.noSignalSeconds` although permission
    /// was granted before. Torn down to save power; retried on the next player or device change.
    case noSignal
    /// A Core Audio call failed with this status.
    case coreAudio(OSStatus)
}

struct AudioTapError: Error, Equatable {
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

/// A running tap. `stop()` ends it synchronously (IO stopped, aggregate device and tap
/// destroyed) and is harmless to call twice.
@MainActor protocol AudioTapSession: AnyObject {
    /// Where the realtime callback leaves its levels.
    var sink: AudioLevelSink { get }
    func stop()
}

/// The seam over Core Audio: `CoreAudioTapBackend` in the app, a fake in tests.
@MainActor protocol AudioTapBackend: AnyObject {
    /// Core Audio process objects of `target` and its helpers, now. Empty when none.
    func processes(for target: AudioPlayerTarget) -> [AudioObjectID]
    /// Creates a non-muting process tap on `processes`, a private aggregate device and an IOProc,
    /// and starts IO. The first call ever prompts for System Audio Recording.
    func startTap(processes: [AudioObjectID]) throws -> any AudioTapSession
    /// Listens for sleep, lock, output-device and process-list changes until the token is cancelled.
    func observeSystem(_ handler: @escaping @MainActor @Sendable (AudioSystemEvent) -> Void) -> ObservationToken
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
