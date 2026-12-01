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

    init(audio: any AudioSystem, activities: any ActivityPosting) {
        self.audio = audio
        self.activities = activities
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
            return .failed("This output cannot be muted")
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
            guard audio.setMuted(true, id, .input) else { return .failed("Could not mute the mic") }
            micMutedByQalm = .muteControl(device: id)
        } else if let gain = audio.volume(of: id, .input) {
            guard audio.setVolume(0, of: id, .input) else { return .failed("Could not mute the mic") }
            micMutedByQalm = .gain(device: id, previous: gain)
        } else {
            return .failed("This input has neither a mute control nor a gain")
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
            guard ok else { return .failed("Could not unmute the mic") }
            micMutedByQalm = nil
            activities.end(id: Self.micActivityID)
            onChange?()
            return .done("Mic unmuted")
        }
        // Muted elsewhere (Control Centre, another app): the user asked, so unmute that too.
        guard let id = audio.defaultDevice(.input) else { return .failed("No input device") }
        guard audio.isMuted(id, .input) == true else { return .done("Mic is not muted") }
        guard audio.canSetMute(id, .input), audio.setMuted(false, id, .input) else {
            return .failed("Could not unmute the mic")
        }
        onChange?()
        return .done("Mic unmuted")
    }

    /// Undoes qalm's own mic mute (feature switched off, quit). Leaves a mute made elsewhere.
    func restoreMic() {
        guard micMutedByQalm != nil else { return }
        _ = unmuteMic()
        // Even if the device vanished, never leave the badge lit for a mute we no longer track.
        micMutedByQalm = nil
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
