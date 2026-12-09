import CoreAudio
import AudioToolbox
import Testing
@testable import QalmSensors

/// The volume keys' path through the audio probe (PR 1b): a level, decibel or mute listener reads
/// only those three properties and never re-registers, so a held key's every step arrives at once
/// and in order; anything else takes the full sample.
@Suite struct AudioLevelListenerTests {
    @Test func volumeAndMuteSelectorsTakeTheCheapLevelPath() {
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute,
                         kAudioHardwareServiceDeviceProperty_VirtualMainVolume] {
            #expect(AudioProbe.path(for: selector) == .level)
        }
    }

    @Test func formatStreamAndDeviceSelectorsTakeTheFullSample() {
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyBufferFrameSize,
                         kAudioDevicePropertyDataSource, kAudioDevicePropertyStreams, kAudioDevicePropertyLatency,
                         kAudioDevicePropertySafetyOffset, kAudioStreamPropertyPhysicalFormat,
                         kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            #expect(AudioProbe.path(for: selector) == .full)
        }
    }
}
