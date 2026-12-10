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

/// Where qalm's mic mutes survive a crash, a quit or an unplugged mic, per device UID: the gain
/// to bring back for a mic muted by gain, and the mics muted by their own mute switch. One record
/// per mic, so muting a second mic never overwrites what the first one needs back.
@MainActor protocol MicGainStoring: AnyObject {
    func load() -> [String: Double]
    func save(uid: String, gain: Double)
    func clear(uid: String)
    /// Mics qalm muted with their own mute switch and has not unmuted yet.
    func loadSwitchHolds() -> Set<String>
    func saveSwitchHold(uid: String)
    func clearSwitchHold(uid: String)
}

/// Default for tests and previews: nothing outlives the process.
@MainActor final class InMemoryMicGainStore: MicGainStoring {
    private var records: [String: Double]
    private var switchHolds: Set<String>
    init(_ records: [String: Double] = [:], switchHolds: Set<String> = []) {
        self.records = records
        self.switchHolds = switchHolds
    }
    func load() -> [String: Double] { records }
    func save(uid: String, gain: Double) { records[uid] = gain }
    func clear(uid: String) { records.removeValue(forKey: uid) }
    func loadSwitchHolds() -> Set<String> { switchHolds }
    func saveSwitchHold(uid: String) { switchHolds.insert(uid) }
    func clearSwitchHold(uid: String) { switchHolds.remove(uid) }
}

extension SettingKey where Value == [String: Double] {
    /// The mic gain to put back, per device UID, while qalm holds a mic muted by gain.
    static let controlMicGainBeforeMute = SettingKey<[String: Double]>("control.mic.gainBeforeMute", default: [:])
}

extension SettingKey where Value == [String] {
    /// UIDs of the mics qalm muted with their own mute switch and has not unmuted yet.
    static let controlMicMutedBySwitch = SettingKey<[String]>("control.mic.mutedBySwitch", default: [])
}

/// The records live in settings.json (`control.mic.gainBeforeMute`), not UserDefaults: written
/// when qalm mutes by gain, removed when it puts the level back. Each change goes to disk at
/// once (`flush`), so a crash right after muting still leaves the record behind.
@MainActor final class SettingsMicGainStore: MicGainStoring {
    /// Where earlier builds kept the record: UserDefaults, as `["uid": String, "gain": Double]`.
    static let legacyDefaultsKey = "control.mic.gainBeforeMute"

    private let settings: any SettingsStoring
    private let flush: @MainActor () -> Void

    /// Moves a record left in `legacyDefaults` into settings.json, once: it is copied (a record
    /// already in settings.json for that mic wins), written to disk, and only then is the old key
    /// removed. Does nothing once the old key is gone.
    init(settings: any SettingsStoring, flush: @escaping @MainActor () -> Void = {}, legacyDefaults: UserDefaults?) {
        self.settings = settings
        self.flush = flush
        if let legacyDefaults { migrate(from: legacyDefaults) }
    }

    func load() -> [String: Double] { settings.get(.controlMicGainBeforeMute) }

    func save(uid: String, gain: Double) {
        var records = load()
        records[uid] = gain
        settings.set(.controlMicGainBeforeMute, records)
        flush()
    }

    func clear(uid: String) {
        var records = load()
        guard records.removeValue(forKey: uid) != nil else { return }
        settings.set(.controlMicGainBeforeMute, records)
        flush()
    }

    func loadSwitchHolds() -> Set<String> { Set(settings.get(.controlMicMutedBySwitch)) }

    func saveSwitchHold(uid: String) {
        var holds = settings.get(.controlMicMutedBySwitch)
        guard !holds.contains(uid) else { return }
        holds.append(uid)
        settings.set(.controlMicMutedBySwitch, holds)
        flush()
    }

    func clearSwitchHold(uid: String) {
        var holds = settings.get(.controlMicMutedBySwitch)
        guard holds.contains(uid) else { return }
        holds.removeAll { $0 == uid }
        settings.set(.controlMicMutedBySwitch, holds)
        flush()
    }

    private func migrate(from defaults: UserDefaults) {
        guard defaults.object(forKey: Self.legacyDefaultsKey) != nil else { return }
        if let dict = defaults.dictionary(forKey: Self.legacyDefaultsKey), let uid = dict["uid"] as? String,
           !uid.isEmpty, let gain = dict["gain"] as? Double, gain.isFinite {
            var records = load()
            if records[uid] == nil {
                records[uid] = min(max(gain, 0), 1)
                settings.set(.controlMicGainBeforeMute, records)
            }
            flush()
        }
        defaults.removeObject(forKey: Self.legacyDefaultsKey)
    }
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

    /// How qalm muted the mic, so it can undo exactly that. Keyed by the device UID: the
    /// `AudioObjectID` changes when a device is plugged in again, the UID does not.
    enum MicMute: Equatable, Sendable {
        case muteControl(uid: String)
        case gain(uid: String, previous: Double)

        var uid: String {
            switch self { case .muteControl(let u), .gain(let u, _): return u }
        }
    }

    static let micActivityID = "control.micMuted"
    /// One volume key press on macOS.
    static let volumeStep = 1.0 / 16.0
    /// An input gain below this counts as "still muted by qalm".
    private static let silentGain = 0.01

    private let audio: any AudioSystem
    private let activities: any ActivityPosting
    /// The one mic qalm holds muted. Muting another mic puts this one back first.
    private(set) var micMutedByQalm: MicMute?
    var onChange: (@MainActor () -> Void)?

    private let gainStore: any MicGainStoring
    /// Mics qalm tried to put back this session while they were unplugged. When one returns its
    /// level goes straight back: the user had already moved on from it.
    private var owedRestores: Set<String> = []

    init(audio: any AudioSystem, activities: any ActivityPosting,
         gainStore: any MicGainStoring = InMemoryMicGainStore()) {
        self.audio = audio
        self.activities = activities
        self.gainStore = gainStore
    }

    /// True while a saved record (a gain to put back, or a mute switch to turn off) waits for
    /// its device (unplugged since the crash, the quit or the switch).
    var hasPendingGainRecovery: Bool {
        let held = micMutedByQalm?.uid
        return gainStore.load().keys.contains { $0 != held } || gainStore.loadSwitchHolds().contains { $0 != held }
    }

    /// Recovery after a crash, a quit or a switch while a mic was unplugged: qalm muted a mic (by
    /// gain or by its mute switch) and never undid it. If that mic is still muted, qalm takes the
    /// mute over again (`micMutedByQalm`, badge and Unmute work, and it is undone on unmute or
    /// quit), so a mic is never unmuted silently mid-call. When qalm already holds another mic, or
    /// qalm was undoing this one this session when it went away, the mute is simply undone. If the
    /// user has changed the mic since, the record is dropped. A device that is not attached keeps
    /// its record; call again when one appears.
    func recoverMicGain() {
        let records: [MicMute] = gainStore.load().map { MicMute.gain(uid: $0.key, previous: $0.value) }
            + gainStore.loadSwitchHolds().map { MicMute.muteControl(uid: $0) }
        guard !records.isEmpty else { return }
        let inputs = audio.devices().filter(\.hasInput)
        let defaultUID = audio.defaultDevice(.input).flatMap { id in inputs.first { $0.id == id }?.uid }
        // The current input first, so it is the one taken over when several records wait.
        let ordered = records.sorted { a, b in
            (a.uid == defaultUID) != (b.uid == defaultUID) ? a.uid == defaultUID : a.uid < b.uid
        }
        var changed = false
        for record in ordered where record.uid != micMutedByQalm?.uid {
            guard let device = inputs.first(where: { $0.uid == record.uid }) else { continue }
            guard isStillMuted(record, device.id) else {
                owedRestores.remove(record.uid)
                forget(record)
                continue
            }
            if micMutedByQalm == nil, !owedRestores.contains(record.uid) {
                micMutedByQalm = record
                postMicActivity()
                changed = true
            } else if undo(record, device.id) {
                owedRestores.remove(record.uid)
                forget(record)
            }
        }
        if changed { onChange?() }
    }

    /// Whether the mic still shows qalm's mute: gain near 0, or its mute switch on.
    private func isStillMuted(_ record: MicMute, _ id: UInt32) -> Bool {
        switch record {
        case .gain: return audio.volume(of: id, .input).map { $0 < Self.silentGain } ?? false
        case .muteControl: return audio.isMuted(id, .input) == true
        }
    }

    /// Puts the mic back: its level, or its mute switch off. True when done.
    private func undo(_ record: MicMute, _ id: UInt32) -> Bool {
        switch record {
        case .muteControl: return audio.setMuted(false, id, .input)
        case .gain(_, let previous): return audio.setVolume(previous, of: id, .input)
        }
    }

    /// Drops the saved record of a mute that is undone or no longer applies.
    private func forget(_ record: MicMute) {
        switch record {
        case .muteControl(let uid): gainStore.clearSwitchHold(uid: uid)
        case .gain(let uid, _): gainStore.clear(uid: uid)
        }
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

    /// 0...100. Not-a-number and infinity count as 0, so no caller can reach `Int(nan)`.
    static func clampPercent(_ percent: Double) -> Double {
        guard percent.isFinite else { return 0 }
        return min(max(percent, 0), 100)
    }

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
        if let record = micMutedByQalm, deviceUID(of: id) == record.uid { return true }
        return audio.isMuted(id, .input) ?? false
    }

    func toggleMic() -> Outcome { setMicMuted(!isMicMuted) }

    func setMicMuted(_ muted: Bool) -> Outcome {
        muted ? muteMic() : unmuteMic()
    }

    private func muteMic() -> Outcome {
        guard let id = audio.defaultDevice(.input) else { return .failed("No input device") }
        if isMicMuted { return .done("Mic already muted") }
        let uid = deviceUID(of: id)
        let byControl = audio.canSetMute(id, .input)
        let gain = byControl ? nil : audio.volume(of: id, .input)
        guard byControl || gain != nil else { return .failed("This microphone can't be muted from qalm") }
        // The user switched inputs since qalm muted one: put that one back first, so its mute or
        // level is never left behind. If it is unplugged, its gain record waits for it.
        if let held = micMutedByQalm, !undoQalmMute() {
            // No longer tracked, so its badge goes now: if the new mute fails, nothing stays lit.
            owedRestores.insert(held.uid)
            micMutedByQalm = nil
            activities.end(id: Self.micActivityID)
            onChange?()
        }
        if byControl {
            guard audio.setMuted(true, id, .input) else { return .failed("qalm couldn't mute the microphone") }
            micMutedByQalm = .muteControl(uid: uid)
            owedRestores.remove(uid)
            gainStore.saveSwitchHold(uid: uid)
        } else if let gain {
            guard audio.setVolume(0, of: id, .input) else { return .failed("qalm couldn't mute the microphone") }
            // Still at 0 from a mute qalm never put back: the saved level is the one to restore.
            let previous = gain < Self.silentGain ? (gainStore.load()[uid] ?? gain) : gain
            micMutedByQalm = .gain(uid: uid, previous: previous)
            owedRestores.remove(uid)
            gainStore.save(uid: uid, gain: previous)
        }
        postMicActivity()
        onChange?()
        return .done("Mic muted")
    }

    private func unmuteMic() -> Outcome {
        if micMutedByQalm != nil {
            guard undoQalmMute() else { return .failed("qalm couldn't unmute the microphone") }
            onChange?()
            return .done("Mic unmuted")
        }
        // Muted elsewhere (Control Center, another app): the user asked, so unmute that too.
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
        guard let held = micMutedByQalm else { return }
        if !undoQalmMute() {
            // Even if the device vanished, never leave the badge lit for a mute we no longer track;
            // but keep the saved gain, so it is put back when the mic returns or at the next launch.
            owedRestores.insert(held.uid)
            micMutedByQalm = nil
            activities.end(id: Self.micActivityID)
        }
        onChange?()
    }

    /// Puts back what qalm did to the mic it holds, found by UID so a device plugged in again
    /// (new `AudioObjectID`) still works. True when undone; on failure nothing changes.
    private func undoQalmMute() -> Bool {
        guard let record = micMutedByQalm else { return true }
        guard let id = inputID(uid: record.uid), undo(record, id) else { return false }
        micMutedByQalm = nil
        owedRestores.remove(record.uid)
        forget(record)
        activities.end(id: Self.micActivityID)
        return true
    }

    /// The UID qalm keys a device by (CoreAudio's own fallback when it has none).
    private func deviceUID(of id: UInt32) -> String {
        audio.devices().first { $0.id == id }?.uid ?? "\(id)"
    }

    /// The current ID of the input with `uid`, nil when it is not attached.
    private func inputID(uid: String) -> UInt32? {
        audio.devices().first { $0.uid == uid && $0.hasInput }?.id
    }

    private func postMicActivity() {
        let name = micMutedByQalm.flatMap { held in audio.devices().first { $0.uid == held.uid }?.name }
        activities.post(Activity(
            id: Self.micActivityID, kind: .audio, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "mic.slash.fill", tint: .caution),
            readout: .text("MIC OFF"),
            title: "Mic muted by qalm",
            subtitle: name ?? currentDevice(.input)?.name,
            actions: [ActivityAction(id: "control.micUnmute", title: "Unmute", symbol: "mic") { [weak self] in
                _ = self?.setMicMuted(false)
            }]))
    }
}
