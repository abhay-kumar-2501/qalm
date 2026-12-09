import AudioToolbox
import CoreAudio
import Foundation
import QalmCore

/// The live `AudioSystem`: public CoreAudio HAL properties only. This file is the only place in
/// qalm that calls `AudioObjectSetPropertyData` (spec C11, checked by scripts/check-isolation.sh).
/// Every write is one the user asked for and matches a Control Centre control: the default
/// device, the volume, the mute switch.
@MainActor final class CoreAudioSystem: AudioSystem {
    init() {}

    func devices() -> [AudioDevice] {
        let ids: [AudioObjectID] = readArray(AudioObjectID(kAudioObjectSystemObject),
                                             address(kAudioHardwarePropertyDevices))
        return ids.compactMap { id in
            let hasOutput = streamCount(id, .output) > 0
            let hasInput = streamCount(id, .input) > 0
            guard hasOutput || hasInput else { return nil }
            let uid = readString(id, kAudioDevicePropertyDeviceUID)
            // qalm's own level meter and hidden devices are never offered: picking one would
            // route sound to a device that disappears.
            guard !OwnAudioDevices.isExcluded(uid: uid, hidden: isHidden(id)) else { return nil }
            return AudioDevice(id: id,
                               name: readString(id, kAudioObjectPropertyName) ?? "Device \(id)",
                               uid: uid ?? "\(id)",
                               hasOutput: hasOutput, hasInput: hasInput)
        }
    }

    func defaultDevice(_ scope: AudioScope) -> UInt32? {
        var id = AudioObjectID(0)
        var addr = address(scope == .output ? kAudioHardwarePropertyDefaultOutputDevice
                                            : kAudioHardwarePropertyDefaultInputDevice)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    func setDefaultDevice(_ id: UInt32, _ scope: AudioScope) -> Bool {
        var device = AudioObjectID(id)
        var addr = address(scope == .output ? kAudioHardwarePropertyDefaultOutputDevice
                                            : kAudioHardwarePropertyDefaultInputDevice)
        let size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &device) == noErr
    }

    func volume(of id: UInt32, _ scope: AudioScope) -> Double? {
        // The virtual main volume (what the volume keys move); else the main element's scalar.
        for var addr in volumeAddresses(scope) where AudioObjectHasProperty(id, &addr) {
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr { return Double(value) }
        }
        return nil
    }

    func setVolume(_ value: Double, of id: UInt32, _ scope: AudioScope) -> Bool {
        var scalar = Float32(min(max(value, 0), 1))
        for var addr in volumeAddresses(scope) where AudioObjectHasProperty(id, &addr) && isSettable(id, &addr) {
            if AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr {
                return true
            }
        }
        return false
    }

    func isMuted(_ id: UInt32, _ scope: AudioScope) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, scope: coreScope(scope))
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    func canSetMute(_ id: UInt32, _ scope: AudioScope) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope: coreScope(scope))
        return AudioObjectHasProperty(id, &addr) && isSettable(id, &addr)
    }

    func setMuted(_ muted: Bool, _ id: UInt32, _ scope: AudioScope) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope: coreScope(scope))
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    // MARK: Helpers

    private func coreScope(_ scope: AudioScope) -> AudioObjectPropertyScope {
        scope == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
    }

    private func address(_ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func volumeAddresses(_ scope: AudioScope) -> [AudioObjectPropertyAddress] {
        [address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: coreScope(scope)),
         address(kAudioDevicePropertyVolumeScalar, scope: coreScope(scope))]
    }

    private func isSettable(_ id: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    private func isHidden(_ id: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyIsHidden)
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr && value != 0
    }

    private func streamCount(_ id: AudioObjectID, _ scope: AudioScope) -> Int {
        var addr = address(kAudioDevicePropertyStreams, scope: coreScope(scope))
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private func readArray(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var addr = addr
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private func readString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue() else { return nil }
        return string as String
    }
}
