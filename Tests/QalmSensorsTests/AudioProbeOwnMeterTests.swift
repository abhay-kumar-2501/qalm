import Testing
@testable import QalmSensors

/// Review round 3 item 1: qalm's own level-meter aggregate device (the Island's live waveform)
/// never counts as "microphone in use".
@Suite struct AudioProbeOwnMeterTests {
    @Test func qalmsLevelMeterIsNotAMicrophone() {
        #expect(AudioProbe.ownLevelMeterUIDPrefix == "dev.qalm.levelmeter.")   // = CoreAudioTapSession.aggregateUIDPrefix
        #expect(!AudioProbe.countsAsMicrophone(uid: "dev.qalm.levelmeter.1234", hasInput: true, running: true))
        #expect(AudioProbe.countsAsMicrophone(uid: "BuiltInMicrophoneDevice", hasInput: true, running: true))
        #expect(AudioProbe.countsAsMicrophone(uid: nil, hasInput: true, running: true))
        #expect(!AudioProbe.countsAsMicrophone(uid: "BuiltInMicrophoneDevice", hasInput: true, running: false))
        #expect(!AudioProbe.countsAsMicrophone(uid: "BuiltInSpeakerDevice", hasInput: false, running: true))
    }
}
