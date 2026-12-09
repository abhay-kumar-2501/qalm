import QalmCore
import Testing
@testable import QalmControl

@MainActor struct AudioControllerTests {
    @MainActor struct Rig {
        let audio = FakeAudio.standard()
        let activities = RecordingActivities()
        let controller: AudioController
        init() { controller = AudioController(audio: audio, activities: activities) }
    }

    @Test func deviceListsFilterByScopeWithTheCurrentFirst() {
        let rig = Rig()
        #expect(rig.controller.devices(.output).map(\.name) == ["MacBook Air Speakers", "AirPods Pro"])
        #expect(rig.controller.devices(.input).map(\.name) == ["AirPods Pro", "USB Mic"])
        rig.audio.defaults[.output] = 3
        #expect(rig.controller.devices(.output).first?.name == "AirPods Pro")
        #expect(!rig.controller.devices(.output).contains { $0.name == "Aggregate" })
    }

    @Test func selectingSetsTheDefaultDevice() {
        let rig = Rig()
        let pods = rig.controller.devices(.output).first { $0.uid == "pods" }!
        #expect(rig.controller.select(pods, .output) == .done("Output: AirPods Pro"))
        #expect(rig.audio.defaults[.output] == 3)
        let usb = rig.audio.deviceList[1]
        #expect(rig.controller.select(usb, .output) == .failed("USB Mic has no output"))
        rig.audio.refuseDefault = true
        #expect(rig.controller.select(pods, .input).verbOutcome == .failed("Could not switch the input to AirPods Pro"))
    }

    @Test func selectingByName() {
        let rig = Rig()
        #expect(rig.controller.select(named: "airpods pro", .output) == .done("Output: AirPods Pro"))
        #expect(rig.controller.select(named: "usb", .input) == .done("Input: USB Mic"))
        #expect(rig.controller.device(named: "a", .output) == nil)          // ambiguous
        if case .failed = rig.controller.select(named: "Nope", .output) {} else { Issue.record("expected failure") }
    }

    @Test func volumeIsClampedAndStepped() {
        let rig = Rig()
        #expect(rig.controller.setVolume(percent: 40) == .done("Volume 40%"))
        #expect(rig.controller.outputVolumePercent == 40)
        #expect(rig.controller.setVolume(percent: 140) == .done("Volume 100%"))
        #expect(rig.controller.setVolume(percent: -5) == .done("Volume 0%"))
        _ = rig.controller.setVolume(percent: 50)
        _ = rig.controller.stepVolume(up: true)
        #expect(rig.controller.outputVolumePercent == 56)    // one 1/16 step, as the keys do
        _ = rig.controller.setVolume(percent: 100)
        _ = rig.controller.stepVolume(up: true)
        #expect(rig.controller.outputVolumePercent == 100)
        #expect(AudioController.clampPercent(250) == 100)
        #expect(AudioController.clampPercent(-1) == 0)
    }

    @Test func notANumberOrInfinityNeverReachesTheDevice() {
        #expect(AudioController.clampPercent(.nan) == 0)
        #expect(AudioController.clampPercent(.infinity) == 0)
        #expect(AudioController.clampPercent(-.infinity) == 0)
        let rig = Rig()
        #expect(rig.controller.setVolume(percent: .nan) == .done("Volume 0%"))
        #expect(rig.controller.setVolume(percent: .infinity) == .done("Volume 0%"))
    }

    @Test func settingALevelUnmutesTheOutput() {
        let rig = Rig()
        #expect(rig.controller.setOutputMuted(true) == .done("Output muted"))
        #expect(rig.controller.isOutputMuted)
        _ = rig.controller.setVolume(percent: 30)
        #expect(!rig.controller.isOutputMuted)
    }

    @Test func micMuteUsesTheMuteControl() {
        let rig = Rig()
        #expect(rig.controller.toggleMic() == .done("Mic muted"))
        #expect(rig.audio.state[FakeAudio.key(3, .input)]?.muted == true)
        #expect(rig.controller.micMutedByQalm == .muteControl(uid: "pods"))
        let activity = rig.activities.current.first
        #expect(activity?.id == "control.micMuted")
        #expect(activity?.kind == .audio)
        #expect(activity?.lifetime == .ongoing)
        #expect(rig.controller.isMicMuted)

        #expect(rig.controller.toggleMic() == .done("Mic unmuted"))
        #expect(rig.audio.state[FakeAudio.key(3, .input)]?.muted == false)
        #expect(rig.controller.micMutedByQalm == nil)
        #expect(!rig.activities.isLive("control.micMuted"))
    }

    @Test func micWithoutMuteControlFallsBackToGainAndRestoresIt() {
        let rig = Rig()
        rig.audio.defaults[.input] = 2      // USB mic: gain 0.6, no mute control
        #expect(rig.controller.setMicMuted(true) == .done("Mic muted"))
        #expect(rig.audio.state[FakeAudio.key(2, .input)]?.volume == 0)
        #expect(rig.controller.micMutedByQalm == .gain(uid: "usb", previous: 0.6))
        #expect(rig.controller.isMicMuted)
        #expect(rig.controller.setMicMuted(true) == .done("Mic already muted"))
        #expect(rig.controller.setMicMuted(false) == .done("Mic unmuted"))
        #expect(rig.audio.state[FakeAudio.key(2, .input)]?.volume == 0.6)
    }

    @Test func unmuteRestoresTheDeviceQalmMutedEvenAfterASwitch() {
        let rig = Rig()
        _ = rig.controller.setMicMuted(true)            // AirPods muted
        rig.audio.defaults[.input] = 2                  // user switches input
        rig.controller.restoreMic()
        #expect(rig.audio.state[FakeAudio.key(3, .input)]?.muted == false)
        #expect(!rig.activities.isLive("control.micMuted"))
    }

    @Test func restoreLeavesAMuteMadeElsewhere() {
        let rig = Rig()
        rig.audio.state[FakeAudio.key(3, .input)]?.muted = true     // muted in Control Centre
        rig.controller.restoreMic()
        #expect(rig.audio.state[FakeAudio.key(3, .input)]?.muted == true)
        #expect(rig.audio.writes.isEmpty)
        // An explicit unmute from the user does unmute it.
        #expect(rig.controller.setMicMuted(false) == .done("Mic unmuted"))
        #expect(rig.audio.state[FakeAudio.key(3, .input)]?.muted == false)
    }

    @Test func activityUnmuteAction() {
        let rig = Rig()
        _ = rig.controller.setMicMuted(true)
        rig.activities.current.first?.actions.first?.run()
        #expect(!rig.controller.isMicMuted)
    }
}

@MainActor struct AudioProviderTests {
    @Test func outputListsDevicesAndReturnSelects() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.audio")
        let items = await rows(provider, "output")
        #expect(items.map(\.title) == ["MacBook Air Speakers", "AirPods Pro"])
        #expect(items.first?.subtitle == "Current output")
        let pods = try #require(items.last)
        #expect(isDismiss(await pods.action(h.commandContext())))
        #expect(h.audio.defaults[.output] == 3)

        let filtered = await rows(provider, "input usb")
        #expect(filtered.map(\.title) == ["USB Mic"])
    }

    @Test func volumeRows() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.audio")
        let set = try #require(await rows(provider, "volume 40").first)
        #expect(set.title == "Set volume to 40%")
        #expect(set.score == ControlRanking.argumentScore)
        _ = await set.action(h.commandContext())
        #expect(h.feature.audio.outputVolumePercent == 40)
        #expect(try #require(await rows(provider, "volume 400").first).title == "Set volume to 100%")
        #expect(try #require(await rows(provider, "volume up").first).title == "Volume up (now 40%)")
        #expect(await rows(provider, "volume loud").isEmpty)
        #expect(try #require(await rows(provider, "volume").first).title == "Volume: 40%")
    }

    @Test func muteRows() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.audio")
        let mute = try #require(await rows(provider, "mute").first)
        #expect(mute.title == "Mute output")
        _ = await mute.action(h.commandContext())
        #expect(h.feature.audio.isOutputMuted)
        #expect(try #require(await rows(provider, "mute").first).title == "Unmute output")

        let mic = try #require(await rows(provider, "mute mic").first)
        #expect(mic.title == "Mute microphone")
        _ = await mic.action(h.commandContext())
        #expect(h.feature.audio.isMicMuted)
        #expect(try #require(await rows(provider, "unmute mic").first).title == "Unmute microphone")
    }

    @Test func aRefusedAudioCommandIsSurfacedNotSilent() async throws {
        let h = ControlHarness()
        h.feature.start()
        h.audio.defaults[.input] = 2
        h.audio.state[FakeAudio.key(2, .input)] = .init(volume: nil, muted: nil)   // no mute, no gain
        let provider = h.provider("control.audio")
        let mic = try #require(await rows(provider, "mute mic").first)
        _ = await mic.action(h.commandContext())
        #expect(h.notices.shown.last?.message == "This microphone can't be muted from qalm")
        h.audio.state[FakeAudio.key(1, .output)]?.muteSettable = false
        let mute = try #require(await rows(provider, "mute").first)
        _ = await mute.action(h.commandContext())
        #expect(h.notices.shown.last?.message == "This output can't be muted from qalm")
    }

    @Test func micMutedByAGainCrashIsReownedAtNextLaunchNotSilentlyUnmuted() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        audio.defaults[.input] = 2
        let first = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = first.setMicMuted(true)
        // Crash: `first` never restores. A new run takes the mute over, so the badge and Unmute work.
        let activities = RecordingActivities()
        let second = AudioController(audio: audio, activities: activities, gainStore: store)
        second.recoverMicGain()
        #expect(audio.state[FakeAudio.key(2, .input)]?.volume == 0)         // nothing changed mid-call
        #expect(second.micMutedByQalm == .gain(uid: "usb", previous: 0.6))
        #expect(activities.isLive("control.micMuted"))
        #expect(second.setMicMuted(false) == .done("Mic unmuted"))
        #expect(audio.state[FakeAudio.key(2, .input)]?.volume == 0.6)
        #expect(store.load().isEmpty)
    }

    @Test func recoveryDropsTheRecordWhenTheUserSetALevelSince() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        store.save(uid: "usb", gain: 0.6)
        audio.state[FakeAudio.key(2, .input)]?.volume = 0.3
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        c.recoverMicGain()
        #expect(audio.state[FakeAudio.key(2, .input)]?.volume == 0.3)
        #expect(c.micMutedByQalm == nil)
        #expect(store.load().isEmpty)
    }

    @Test func recordSurvivesAnUnpluggedMicAndRecoversWhenItReturns() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        let usb = audio.deviceList.remove(at: 1)
        store.save(uid: "usb", gain: 0.6)
        audio.state[FakeAudio.key(2, .input)]?.volume = 0
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        c.recoverMicGain()
        #expect(!store.load().isEmpty)
        #expect(c.hasPendingGainRecovery)
        audio.deviceList.append(usb)                 // plugged in during the session
        c.recoverMicGain()
        #expect(c.micMutedByQalm == .gain(uid: "usb", previous: 0.6))
        #expect(!c.hasPendingGainRecovery)
    }

    @Test func aFailedRestoreKeepsTheSavedGain() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        audio.defaults[.input] = 2
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)
        audio.state[FakeAudio.key(2, .input)]?.volumeSettable = false
        c.restoreMic()
        #expect(store.load() == ["usb": 0.6])
    }

    @Test func unmuteClearsTheSavedGain() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        audio.defaults[.input] = 2
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)
        _ = c.setMicMuted(false)
        #expect(store.load().isEmpty)
    }

    @Test func fuzzyRowsScoreInTheCommandBand() async {
        let h = ControlHarness()
        let items = await rows(h.provider("control.audio"), "micro")
        #expect(items.contains { $0.title == "Mute microphone" })
        #expect(items.allSatisfy { $0.score >= 0.5 && $0.score <= 0.9 })
        #expect(await rows(h.provider("control.audio"), "xqzv").isEmpty)
    }
}

/// Mic mute across input switches and re-plugs (fake CoreAudio only).
@MainActor struct MicMuteDeviceChangeTests {
    static func key(_ id: UInt32) -> String { FakeAudio.key(id, .input) }

    /// AirPods without a mute switch, so both mics mute by gain (0.6 USB, 0.8 AirPods).
    static func twoGainMics() -> FakeAudio {
        let audio = FakeAudio.standard()
        audio.state[key(3)] = .init(volume: 0.8, muted: nil)
        audio.defaults[.input] = 2
        return audio
    }

    @Test func mutingASecondMicPutsTheFirstBackAndQuitRestoresBoth() {
        let store = InMemoryMicGainStore()
        let audio = Self.twoGainMics()
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        #expect(c.setMicMuted(true) == .done("Mic muted"))          // USB at 0
        audio.defaults[.input] = 3                                   // the user switches to the AirPods
        #expect(!c.isMicMuted)
        #expect(c.setMicMuted(true) == .done("Mic muted"))
        #expect(audio.state[Self.key(2)]?.volume == 0.6)             // the first mic is back
        #expect(audio.state[Self.key(3)]?.volume == 0)
        #expect(store.load() == ["pods": 0.8])
        c.restoreMic()                                               // quit
        #expect(audio.state[Self.key(2)]?.volume == 0.6)
        #expect(audio.state[Self.key(3)]?.volume == 0.8)
        #expect(store.load().isEmpty)
    }

    @Test func aMuteSwitchMicIsPutBackToo() {
        let audio = FakeAudio.standard()                             // AirPods have a mute switch
        let c = AudioController(audio: audio, activities: RecordingActivities())
        _ = c.setMicMuted(true)
        audio.defaults[.input] = 2
        _ = c.setMicMuted(true)
        #expect(audio.state[Self.key(3)]?.muted == false)
        #expect(audio.state[Self.key(2)]?.volume == 0)
        c.restoreMic()
        #expect(audio.state[Self.key(2)]?.volume == 0.6)
    }

    @Test func aFirstMicUnpluggedMeanwhileGetsItsLevelBackWhenItReturns() {
        let store = InMemoryMicGainStore()
        let audio = Self.twoGainMics()
        let activities = RecordingActivities()
        let c = AudioController(audio: audio, activities: activities, gainStore: store)
        _ = c.setMicMuted(true)                                      // USB at 0
        let usb = audio.deviceList.remove(at: 1)                     // unplugged
        audio.defaults[.input] = 3
        #expect(c.setMicMuted(true) == .done("Mic muted"))
        #expect(store.load() == ["usb": 0.6, "pods": 0.8])           // nothing overwritten
        #expect(c.micMutedByQalm == .gain(uid: "pods", previous: 0.8))
        #expect(c.hasPendingGainRecovery)
        audio.deviceList.insert(usb, at: 1)                          // plugged back in
        c.recoverMicGain()
        #expect(audio.state[Self.key(2)]?.volume == 0.6)             // put straight back
        #expect(c.micMutedByQalm == .gain(uid: "pods", previous: 0.8))
        #expect(store.load() == ["pods": 0.8])
        #expect(!c.hasPendingGainRecovery)
        c.restoreMic()
        #expect(audio.state[Self.key(3)]?.volume == 0.8)
        #expect(store.load().isEmpty)
    }

    @Test func remutingAMicLeftAtZeroKeepsItsRealLevel() {
        let store = InMemoryMicGainStore(["usb": 0.6])               // never put back (Sensors off, no recovery event)
        let audio = FakeAudio.standard()
        audio.state[Self.key(2)]?.volume = 0
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)                                      // the AirPods
        audio.defaults[.input] = 2
        audio.state[Self.key(2)]?.volume = 0.0001
        _ = c.setMicMuted(true)
        #expect(store.load()["usb"] == 0.6)
        _ = c.setMicMuted(false)
        #expect(audio.state[Self.key(2)]?.volume == 0.6)
    }

    @Test func unmuteFindsAMuteSwitchMicPluggedInAgainByItsUID() {
        let audio = FakeAudio.standard()
        let activities = RecordingActivities()
        let c = AudioController(audio: audio, activities: activities)
        _ = c.setMicMuted(true)                                      // AirPods, ID 3
        // Plugged in again: same UID, new AudioObjectID.
        audio.deviceList[2] = AudioDevice(id: 9, name: "AirPods Pro", uid: "pods", hasOutput: true, hasInput: true)
        audio.state[Self.key(9)] = audio.state[Self.key(3)]
        audio.state[Self.key(3)] = nil
        audio.defaults[.input] = 9
        #expect(c.isMicMuted)
        #expect(c.setMicMuted(false) == .done("Mic unmuted"))
        #expect(audio.state[Self.key(9)]?.muted == false)
        #expect(!activities.isLive(AudioController.micActivityID))
    }

    @Test func aMuteSwitchMicUnpluggedAtTheSwitchIsUnmutedWhenItReturns() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()                             // AirPods have a mute switch
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)
        #expect(store.loadSwitchHolds() == ["pods"])                 // saved, not memory only
        let pods = audio.deviceList.remove(at: 2)                    // unplugged
        audio.defaults[.input] = 2
        #expect(c.setMicMuted(true) == .done("Mic muted"))           // the USB mic, by gain
        #expect(c.hasPendingGainRecovery)
        audio.deviceList.insert(pods, at: 2)                         // back, still muted
        c.recoverMicGain()
        #expect(audio.state[Self.key(3)]?.muted == false)
        #expect(store.loadSwitchHolds().isEmpty)
        #expect(c.micMutedByQalm == .gain(uid: "usb", previous: 0.6))
        #expect(!c.hasPendingGainRecovery)
    }

    @Test func aMuteSwitchMicUnpluggedAtQuitIsPutBackAfterTheNextLaunch() {
        let settings = MemorySettings()
        let audio = FakeAudio.standard()
        let first = AudioController(audio: audio, activities: RecordingActivities(),
                                    gainStore: SettingsMicGainStore(settings: settings, legacyDefaults: nil))
        _ = first.setMicMuted(true)
        let pods = audio.deviceList.remove(at: 2)                    // unplugged
        first.restoreMic()                                           // quit: can't reach it
        #expect(settings.get(.controlMicMutedBySwitch) == ["pods"])  // survives in settings.json
        // Next launch, the AirPods come back still muted: qalm owns the mute again, Unmute works.
        audio.deviceList.insert(pods, at: 2)
        let activities = RecordingActivities()
        let second = AudioController(audio: audio, activities: activities,
                                     gainStore: SettingsMicGainStore(settings: settings, legacyDefaults: nil))
        #expect(second.hasPendingGainRecovery)
        second.recoverMicGain()
        #expect(second.micMutedByQalm == .muteControl(uid: "pods"))
        #expect(activities.isLive(AudioController.micActivityID))
        #expect(second.setMicMuted(false) == .done("Mic unmuted"))
        #expect(audio.state[Self.key(3)]?.muted == false)
        #expect(settings.get(.controlMicMutedBySwitch).isEmpty)
    }

    @Test func aMuteSwitchRecordIsDroppedWhenTheUserUnmutedTheMicElsewhere() {
        let store = InMemoryMicGainStore(switchHolds: ["pods"])
        let audio = FakeAudio.standard()                             // AirPods not muted
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        c.recoverMicGain()
        #expect(c.micMutedByQalm == nil)
        #expect(store.loadSwitchHolds().isEmpty)
        #expect(!audio.writes.contains { $0.hasPrefix("mute.") })
    }

    @Test func aFailedNewMuteNeverLeavesTheBadgeLit() {
        let store = InMemoryMicGainStore()
        let audio = Self.twoGainMics()
        let activities = RecordingActivities()
        let c = AudioController(audio: audio, activities: activities, gainStore: store)
        _ = c.setMicMuted(true)                                      // USB at 0
        audio.deviceList.remove(at: 1)                               // unplugged
        audio.defaults[.input] = 3
        audio.state[Self.key(3)]?.volumeSettable = false             // the AirPods refuse
        #expect(c.setMicMuted(true) == .failed("qalm couldn't mute the microphone"))
        #expect(c.micMutedByQalm == nil)
        #expect(!activities.isLive(AudioController.micActivityID))
        #expect(store.load() == ["usb": 0.6])                        // still waits for the USB mic
    }

    @Test func unmuteFindsAGainMicPluggedInAgainByItsUID() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        audio.defaults[.input] = 2
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)
        audio.deviceList[1] = AudioDevice(id: 12, name: "USB Mic", uid: "usb", hasOutput: false, hasInput: true)
        audio.state[Self.key(12)] = audio.state[Self.key(2)]
        audio.state[Self.key(2)] = nil
        audio.defaults[.input] = 12
        c.restoreMic()                                               // quit
        #expect(audio.state[Self.key(12)]?.volume == 0.6)
        #expect(store.load().isEmpty)
    }
}

@MainActor final class FlushCounter {
    var count = 0
    var legacyKeyPresentAtFlush: [Bool] = []
}

/// The gain record lives in settings.json; an old UserDefaults record is moved once.
@MainActor struct MicGainSettingsStoreTests {
    static let legacyKey = SettingsMicGainStore.legacyDefaultsKey

    /// A throwaway defaults domain, never `UserDefaults.standard`.
    static func scratchDefaults() throws -> (UserDefaults, String) {
        let name = "qalm-test-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func recordsLiveInSettingsAndEveryChangeIsWrittenAtOnce() {
        let settings = MemorySettings()
        let flushes = FlushCounter()
        let store = SettingsMicGainStore(settings: settings, flush: { flushes.count += 1 }, legacyDefaults: nil)
        store.save(uid: "usb", gain: 0.6)
        store.save(uid: "pods", gain: 0.8)
        #expect(settings.get(.controlMicGainBeforeMute) == ["usb": 0.6, "pods": 0.8])
        store.clear(uid: "usb")
        #expect(store.load() == ["pods": 0.8])
        #expect(flushes.count == 3)
        store.clear(uid: "nope")
        #expect(flushes.count == 3)
        #expect(SettingKey<[String: Double]>.controlMicGainBeforeMute.name == "control.mic.gainBeforeMute")
    }

    @Test func aLegacyRecordMovesToSettingsOnceAndTheOldKeyIsRemoved() throws {
        let (defaults, name) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["uid": "usb", "gain": 0.6] as [String: Any], forKey: Self.legacyKey)
        let settings = MemorySettings()
        let flushes = FlushCounter()
        let store = SettingsMicGainStore(settings: settings, flush: {
            flushes.count += 1
            flushes.legacyKeyPresentAtFlush.append(defaults.object(forKey: Self.legacyKey) != nil)
        }, legacyDefaults: defaults)
        #expect(store.load() == ["usb": 0.6])
        #expect(flushes.legacyKeyPresentAtFlush == [true])           // on disk before the old key goes
        #expect(defaults.object(forKey: Self.legacyKey) == nil)
        // The next launch has nothing to move, and the saved gain is still there.
        let next = SettingsMicGainStore(settings: settings, flush: { flushes.count += 1 }, legacyDefaults: defaults)
        #expect(next.load() == ["usb": 0.6])
        #expect(flushes.count == 1)
    }

    @Test func aRecordAlreadyInSettingsWinsAndTheOldKeyStillGoes() throws {
        let (defaults, name) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["uid": "usb", "gain": 0.2] as [String: Any], forKey: Self.legacyKey)
        let settings = MemorySettings()
        settings.set(.controlMicGainBeforeMute, ["usb": 0.6])
        let store = SettingsMicGainStore(settings: settings, legacyDefaults: defaults)
        #expect(store.load() == ["usb": 0.6])
        #expect(defaults.object(forKey: Self.legacyKey) == nil)
    }

    @Test func anUnreadableLegacyRecordIsDropped() throws {
        let (defaults, name) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("junk", forKey: Self.legacyKey)
        let store = SettingsMicGainStore(settings: MemorySettings(), legacyDefaults: defaults)
        #expect(store.load().isEmpty)
        #expect(defaults.object(forKey: Self.legacyKey) == nil)
    }

    @Test func aMigratedRecordStillRecoversTheMic() throws {
        let (defaults, name) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["uid": "usb", "gain": 0.6] as [String: Any], forKey: Self.legacyKey)
        let store = SettingsMicGainStore(settings: MemorySettings(), legacyDefaults: defaults)
        let audio = FakeAudio.standard()
        audio.state[FakeAudio.key(2, .input)]?.volume = 0
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        c.recoverMicGain()
        #expect(c.micMutedByQalm == .gain(uid: "usb", previous: 0.6))
        c.restoreMic()
        #expect(audio.state[FakeAudio.key(2, .input)]?.volume == 0.6)
        #expect(store.load().isEmpty)
    }

    @Test func resetAllSettingsKeepsTheRecord() {
        #expect(SettingsReset.moduleKept.contains(SettingKey<[String: Double]>.controlMicGainBeforeMute.name))
        #expect(SettingsReset.moduleKept.contains(SettingKey<[String]>.controlMicMutedBySwitch.name))
    }

    @Test func muteSwitchHoldsLiveInSettingsAndEveryChangeIsWrittenAtOnce() {
        let settings = MemorySettings()
        let flushes = FlushCounter()
        let store = SettingsMicGainStore(settings: settings, flush: { flushes.count += 1 }, legacyDefaults: nil)
        store.saveSwitchHold(uid: "pods")
        store.saveSwitchHold(uid: "pods")                            // no duplicate, no write
        #expect(settings.get(.controlMicMutedBySwitch) == ["pods"])
        #expect(store.loadSwitchHolds() == ["pods"])
        store.clearSwitchHold(uid: "nope")
        store.clearSwitchHold(uid: "pods")
        #expect(store.loadSwitchHolds().isEmpty)
        #expect(flushes.count == 2)
        #expect(SettingKey<[String]>.controlMicMutedBySwitch.name == "control.mic.mutedBySwitch")
    }
}
