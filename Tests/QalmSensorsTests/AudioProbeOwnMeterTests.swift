import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Review round 3 item 1: qalm's own level-meter aggregate device (the Island's live waveform)
/// never counts as "microphone in use". SN-7: it and hidden devices are never listed either.
@Suite struct AudioProbeOwnMeterTests {
    @Test func qalmsLevelMeterIsNotAMicrophone() {
        #expect(AudioProbe.ownLevelMeterUIDPrefix == "dev.qalm.levelmeter.")   // = CoreAudioTapSession.aggregateUIDPrefix
        #expect(OwnAudioDevices.levelMeterUIDPrefix == AudioProbe.ownLevelMeterUIDPrefix)
        #expect(!AudioProbe.countsAsMicrophone(uid: "dev.qalm.levelmeter.1234", hasInput: true, running: true))
        #expect(AudioProbe.countsAsMicrophone(uid: "BuiltInMicrophoneDevice", hasInput: true, running: true))
        #expect(AudioProbe.countsAsMicrophone(uid: nil, hasInput: true, running: true))
        #expect(!AudioProbe.countsAsMicrophone(uid: "BuiltInMicrophoneDevice", hasInput: true, running: false))
        #expect(!AudioProbe.countsAsMicrophone(uid: "BuiltInSpeakerDevice", hasInput: false, running: true))
        #expect(!AudioProbe.countsAsMicrophone(uid: "SomeHiddenAggregate", hidden: true, hasInput: true, running: true))
    }

    @Test func deviceListsSkipTheLevelMeterAndHiddenDevices() {
        #expect(OwnAudioDevices.isExcluded(uid: "dev.qalm.levelmeter.ABC", hidden: false))
        #expect(OwnAudioDevices.isExcluded(uid: "BuiltInSpeakerDevice", hidden: true))
        #expect(!OwnAudioDevices.isExcluded(uid: "BuiltInSpeakerDevice", hidden: false))
        #expect(!OwnAudioDevices.isExcluded(uid: nil, hidden: false))
        let names = AudioProbe.listedNames([
            (name: "MacBook Air Speakers", uid: "BuiltInSpeakerDevice", hidden: false),
            (name: "qalm level meter", uid: "dev.qalm.levelmeter.1234", hidden: false),
            (name: "CADefaultDeviceAggregate", uid: "CADefaultDeviceAggregate-1", hidden: true),
            (name: "USB Mic", uid: "AppleUSBAudioEngine:1", hidden: false),
        ])
        #expect(names == ["MacBook Air Speakers", "USB Mic"])
    }

    /// SN-15: the input leaves exist even when no input device is there at launch, so a mic
    /// plugged in later shows; with no input the device reads "None", so an unplugged one goes.
    @Test func inputLeavesAreAlwaysDeclaredAndNoInputReadsNone() {
        let ids = Set(AudioProbe(backend: FakeAudio().backend).discover().map(\.id))
        for id: MetricID in ["audio.input.device", "audio.input.sampleRate", "audio.input.gain", "audio.input.gainDB",
                             "audio.input.muted", "audio.output.device", "audio.input.inUse"] {
            #expect(ids.contains(id), "\(id) is not declared")
        }
        let none = AudioProbe.inputReadings(nil, at: Date())
        #expect(none.map(\.id) == ["audio.input.device"])
        #expect(none.first?.value == .text("None"))
    }
}
