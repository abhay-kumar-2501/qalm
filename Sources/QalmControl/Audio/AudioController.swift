import Foundation
import QalmCore

enum AudioScope: String, Sendable, CaseIterable { case output, input }

struct AudioDevice: Equatable, Sendable, Identifiable {
    let id: UInt32                    // AudioObjectID
    let name: String
    let uid: String
    let hasOutput: Bool
    let hasInput: Bool

    func has(_ scope: AudioScope) -> Bool { scope == .output ? hasOutput : hasInput }
}

/// Every CoreAudio call qalm makes goes through this protocol. The live implementation
/// (`CoreAudioSystem`) is the only code that calls `AudioObjectSetPropertyData` (spec C11).
@MainActor protocol AudioSystem: AnyObject {
    func devices() -> [AudioDevice]
    func defaultDevice(_ scope: AudioScope) -> UInt32?
    func setDefaultDevice(_ id: UInt32, _ scope: AudioScope) -> Bool
    /// 0...1, nil when the device has no settable volume in that scope.
    func volume(of id: UInt32, _ scope: AudioScope) -> Double?
    func setVolume(_ value: Double, of id: UInt32, _ scope: AudioScope) -> Bool
    /// nil when the device has no mute control in that scope.
    func isMuted(_ id: UInt32, _ scope: AudioScope) -> Bool?
    func canSetMute(_ id: UInt32, _ scope: AudioScope) -> Bool
    func setMuted(_ muted: Bool, _ id: UInt32, _ scope: AudioScope) -> Bool
}

/// Where the pre-mute mic gain survives a crash: device UID and the gain to bring back.
@MainActor protocol MicGainStoring: AnyObject {
    func load() -> (uid: String, gain: Double)?
    func save(uid: String, gain: Double)
    func clear()
}

/// Default for tests and previews: nothing outlives the process.
@MainActor final class InMemoryMicGainStore: MicGainStoring {
    private var record: (uid: String, gain: Double)?
    func load() -> (uid: String, gain: Double)? { record }
    func save(uid: String, gain: Double) { record = (uid, gain) }
    func clear() { record = nil }
}

/// One small record in UserDefaults: written when qalm mutes by gain, removed when it unmutes.
@MainActor final class DefaultsMicGainStore: MicGainStoring {
    private let defaults: UserDefaults
    private static let key = "control.mic.gainBeforeMute"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() -> (uid: String, gain: Double)? {
        guard let dict = defaults.dictionary(forKey: Self.key), let uid = dict["uid"] as? String,
              let gain = dict["gain"] as? Double else { return nil }
        return (uid, gain)
    }
    func save(uid: String, gain: Double) { defaults.set(["uid": uid, "gain": gain], forKey: Self.key) }
    func clear() { defaults.removeObject(forKey: Self.key) }
}

/// Audio control (spec 10.3): output and input device switching, output volume and mute, and
/// mic mute (the device's mute control, or input gain 0 with the old gain remembered).
@MainActor final class AudioController {
    enum Outcome: Equatable, Sendable {
        case done(String)
        case failed(String)

        var message: String { switch self { case .done(let m), .failed(let m): return m } }
        var verbOutcome: VerbOutcome {
            switch self {
            case .done(let m): return .done(m)
            case .failed(let m): return .failed(m)
            }
        }
    }

    /// How qalm muted the mic, so it can undo exactly that.
    enum MicMute: Equatable, Sendable {
        case muteControl(device: UInt32)
        case gain(device: UInt32, previous: Double)

        var device: UInt32 {
            switch self { case .muteControl(let d), .gain(let d, _): return d }
        }
    }

    static let micActivityID = "control.micMuted"
    /// One volume key press on macOS.
    static let volumeStep = 1.0 / 16.0

    private let audio: any AudioSystem
    private let activities: any ActivityPosting
    private(set) var micMutedByQalm: MicMute?
    var onChange: (@MainActor () -> Void)?

    private let gainStore: any MicGainStoring

    init(audio: any AudioSystem, activities: any ActivityPosting,
         gainStore: any MicGainStoring = InMemoryMicGainStore()) {
        self.audio = audio
        self.activities = activities
        self.gainStore = gainStore
    }

    /// True while a saved gain record waits for its device (unplugged since the crash).
    var hasPendingGainRecovery: Bool { gainStore.load() != nil && micMutedByQalm == nil }

    /// Recovery after a crash: qalm muted a mic by gain and never put the level back. If that mic
    /// is still at gain 0, qalm takes the mute over again (`micMutedByQalm`, badge and Unmute work,
    /// and the old level returns on unmute or quit), so nothing changes silently mid-call. If the
    /// user has set a level since, the record is dropped. A device that is not attached keeps its
    /// record; call again when one appears.
    func recoverMicGain() {
        guard micMutedByQalm == nil, let saved = gainStore.load() else { return }
        guard let device = audio.devices().first(where: { $0.uid == saved.uid && $0.hasInput }) else { return }
        guard let now = audio.volume(of: device.id, .input), now < 0.01 else {
            gainStore.clear()
            return
        }
        micMutedByQalm = .gain(device: device.id, previous: saved.gain)
        postMicActivity()
        onChange?()
    }

    // MARK: Devices

    /// Devices with streams in `scope`, the current default first, then by name.
    func devices(_ scope: AudioScope) -> [AudioDevice] {
        let current = audio.defaultDevice(scope)
        return audio.devices()
            .filter { $0.has(scope) }
            .sorted { a, b in
                if (a.id == current) != (b.id == current) { return a.id == current }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    func currentDevice(_ scope: AudioScope) -> AudioDevice? {
        guard let id = audio.defaultDevice(scope) else { return nil }
        return audio.devices().first { $0.id == id }
    }

    func select(_ device: AudioDevice, _ scope: AudioScope) -> Outcome {
        guard device.has(scope) else { return .failed("\(device.name) has no \(scope.rawValue)") }
        guard audio.setDefaultDevice(device.id, scope) else {
            return .failed("Could not switch the \(scope.rawValue) to \(device.name)")
        }
        onChange?()
        return .done("\(scope == .output ? "Output" : "Input"): \(device.name)")
    }

    /// Exact name first (ignoring case), then the only device whose name contains `name`.
    func device(named name: String, _ scope: AudioScope) -> AudioDevice? {
        let all = devices(scope)
        let needle = name.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return nil }
        if let exact = all.first(where: { $0.name.caseInsensitiveCompare(needle) == .orderedSame }) { return exact }
        let partial = all.filter { $0.name.localizedCaseInsensitiveContains(needle) }
        return partial.count == 1 ? partial[0] : nil
    }

    func select(named name: String, _ scope: AudioScope) -> Outcome {
        guard let device = device(named: name, scope) else {
            return .failed("No single \(scope.rawValue) device matches \"\(name)\"")
        }
        return select(device, scope)
    }

    // MARK: Output volume

    /// Output volume 0...100, nil when the device has none.
    var outputVolumePercent: Int? {
        guard let id = audio.defaultDevice(.output), let v = audio.volume(of: id, .output) else { return nil }
        return Int((v * 100).rounded())
    }

    var isOutputMuted: Bool {
        guard let id = audio.defaultDevice(.output) else { return false }
        return audio.isMuted(id, .output) ?? false
    }

    static func clampPercent(_ percent: Double) -> Double { min(max(percent, 0), 100) }

    func setVolume(percent: Double) -> Outcome {
        guard let id = audio.defaultDevice(.output) else { return .failed("No output device") }
        let value = Self.clampPercent(percent) / 100
        guard audio.setVolume(value, of: id, .output) else { return .failed("This output has no volume control") }
        // Setting a level is "I want to hear this": unmute like the volume keys do.
        if value > 0, audio.isMuted(id, .output) == true { _ = audio.setMuted(false, id, .output) }
        onChange?()
        return .done("Volume \(Int((value * 100).rounded()))%")
    }

    func stepVolume(up: Bool) -> Outcome {
        guard let id = audio.defaultDevice(.output), let current = audio.volume(of: id, .output) else {
            return .failed("This output has no volume control")
        }
        let next = min(max(current + (up ? Self.volumeStep : -Self.volumeStep), 0), 1)
        return setVolume(percent: next * 100)
    }

    func setOutputMuted(_ muted: Bool) -> Outcome {
        guard let id = audio.defaultDevice(.output) else { return .failed("No output device") }
        guard audio.canSetMute(id, .output), audio.setMuted(muted, id, .output) else {
            return .failed("This output can't be muted from qalm")
        }
        onChange?()
        return .done(muted ? "Output muted" : "Output unmuted")
    }

    // MARK: Mic

    /// True when the default input is muted (its mute control, or gain 0 from qalm).
    var isMicMuted: Bool {
        guard let id = audio.defaultDevice(.input) else { return false }
        if let record = micMutedByQalm, record.device == id { return true }
        return audio.isMuted(id, .input) ?? false
    }

    func toggleMic() -> Outcome { setMicMuted(!isMicMuted) }

    func setMicMuted(_ muted: Bool) -> Outcome {
        muted ? muteMic() : unmuteMic()
    }

    private func muteMic() -> Outcome {
        guard let id = audio.defaultDevice(.input) else { return .failed("No input device") }
        if isMicMuted { return .done("Mic already muted") }
        if audio.canSetMute(id, .input) {
            guard audio.setMuted(true, id, .input) else { return .failed("qalm couldn't mute the microphone") }
            micMutedByQalm = .muteControl(device: id)
        } else if let gain = audio.volume(of: id, .input) {
            guard audio.setVolume(0, of: id, .input) else { return .failed("qalm couldn't mute the microphone") }
            micMutedByQalm = .gain(device: id, previous: gain)
            if let uid = audio.devices().first(where: { $0.id == id })?.uid { gainStore.save(uid: uid, gain: gain) }
        } else {
            return .failed("This microphone can't be muted from qalm")
        }
        postMicActivity()
        onChange?()
        return .done("Mic muted")
    }

    private func unmuteMic() -> Outcome {
        if let record = micMutedByQalm {
            let ok: Bool
            switch record {
            case .muteControl(let device): ok = audio.setMuted(false, device, .input)
            case .gain(let device, let previous): ok = audio.setVolume(previous, of: device, .input)
            }
            guard ok else { return .failed("qalm couldn't unmute the microphone") }
            micMutedByQalm = nil
            gainStore.clear()
            activities.end(id: Self.micActivityID)
            onChange?()
            return .done("Mic unmuted")
        }
        // Muted elsewhere (Control Centre, another app): the user asked, so unmute that too.
        guard let id = audio.defaultDevice(.input) else { return .failed("No input device") }
        guard audio.isMuted(id, .input) == true else { return .done("Mic is not muted") }
        guard audio.canSetMute(id, .input), audio.setMuted(false, id, .input) else {
            return .failed("qalm couldn't unmute the microphone")
        }
        onChange?()
        return .done("Mic unmuted")
    }

    /// Undoes qalm's own mic mute (feature switched off, quit). Leaves a mute made elsewhere.
    func restoreMic() {
        guard micMutedByQalm != nil else { return }
        let restored: Bool
        if case .done = unmuteMic() { restored = true } else { restored = false }
        // Even if the device vanished, never leave the badge lit for a mute we no longer track;
        // but keep the saved gain unless it was put back, so the next launch can try again.
        micMutedByQalm = nil
        if restored { gainStore.clear() }
        activities.end(id: Self.micActivityID)
    }

    private func postMicActivity() {
        activities.post(Activity(
            id: Self.micActivityID, kind: .audio, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "mic.slash.fill", tint: .caution),
            readout: .text("MIC OFF"),
            title: "Mic muted by qalm",
            subtitle: currentDevice(.input)?.name,
            actions: [ActivityAction(id: "control.micUnmute", title: "Unmute", symbol: "mic") { [weak self] in
                _ = self?.setMicMuted(false)
            }]))
    }
}
