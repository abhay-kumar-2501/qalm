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
        #expect(rig.controller.micMutedByQalm == .muteControl(device: 3))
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
        #expect(rig.controller.micMutedByQalm == .gain(device: 2, previous: 0.6))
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
        #expect(second.micMutedByQalm == .gain(device: 2, previous: 0.6))
        #expect(activities.isLive("control.micMuted"))
        #expect(second.setMicMuted(false) == .done("Mic unmuted"))
        #expect(audio.state[FakeAudio.key(2, .input)]?.volume == 0.6)
        #expect(store.load() == nil)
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
        #expect(store.load() == nil)
    }

    @Test func recordSurvivesAnUnpluggedMicAndRecoversWhenItReturns() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        let usb = audio.deviceList.remove(at: 1)
        store.save(uid: "usb", gain: 0.6)
        audio.state[FakeAudio.key(2, .input)]?.volume = 0
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        c.recoverMicGain()
        #expect(store.load() != nil)
        #expect(c.hasPendingGainRecovery)
        audio.deviceList.append(usb)                 // plugged in during the session
        c.recoverMicGain()
        #expect(c.micMutedByQalm == .gain(device: 2, previous: 0.6))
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
        #expect(store.load()?.uid == "usb")
    }

    @Test func unmuteClearsTheSavedGain() {
        let store = InMemoryMicGainStore()
        let audio = FakeAudio.standard()
        audio.defaults[.input] = 2
        let c = AudioController(audio: audio, activities: RecordingActivities(), gainStore: store)
        _ = c.setMicMuted(true)
        _ = c.setMicMuted(false)
        #expect(store.load() == nil)
    }

    @Test func fuzzyRowsScoreInTheCommandBand() async {
        let h = ControlHarness()
        let items = await rows(h.provider("control.audio"), "micro")
        #expect(items.contains { $0.title == "Mute microphone" })
        #expect(items.allSatisfy { $0.score >= 0.5 && $0.score <= 0.9 })
        #expect(await rows(h.provider("control.audio"), "xqzv").isEmpty)
    }
}
