import CoreAudio
import AudioToolbox
import Foundation

/// Read-only CoreAudio property helpers. Nothing here ever calls `AudioObjectSetPropertyData`.
/// Querying properties needs no microphone permission (SENSORS.md section 3).
enum CoreAudioRead {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// A fixed-size value property, nil when the object lacks it or the read fails.
    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                         as initial: T) -> T? {
        var address = address(selector, scope: scope, element: element)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        buffer.initialize(to: initial)
        defer { buffer.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer) == noErr ? buffer.pointee : nil
    }

    /// The first of main element and channels 1 and 2: devices expose volume, mute and gain on
    /// either the main element or per channel.
    static func firstValue<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope, as initial: T) -> T? {
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            if let v = value(object, selector, scope: scope, element: element, as: initial) { return v }
        }
        return nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr,
              let cf = result?.takeRetainedValue() else { return nil }
        return cf as String
    }

    /// An array of object IDs (devices, streams, process objects).
    static func objectIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultDevice(output: Bool) -> AudioObjectID? {
        let selector = output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
        guard let id = value(system, selector, as: AudioObjectID(0)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func allDevices() -> [AudioObjectID] { objectIDs(system, kAudioHardwarePropertyDevices) }

    static func hasStreams(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    static func transport(_ device: AudioObjectID) -> UInt32? {
        value(device, kAudioDevicePropertyTransportType, as: UInt32(0))
    }
}

/// A set of CoreAudio property listener blocks on one private queue, removed together.
/// Not thread-safe: use it only from `queue`.
final class CoreAudioListeners {
    let queue: DispatchQueue
    private var registrations: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(queue: DispatchQueue) { self.queue = queue }

    func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeWildcard,
             handler: @escaping @Sendable () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementWildcard)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr {
            registrations.append((object, address, block))
        }
    }

    func removeAll() {
        for (object, address, block) in registrations {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
        registrations.removeAll()
    }
}
