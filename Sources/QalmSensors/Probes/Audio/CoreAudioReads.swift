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

/// Which group a listener belongs to, so one object's listeners can be removed without
/// touching the others.
enum AudioListenerKey: Hashable, Sendable {
    /// The system object (default devices, device list, process list).
    case system
    /// A default device's format, stream and level listeners.
    case device(AudioObjectID)
    /// "Running somewhere" on an input-capable device.
    case running(AudioObjectID)
    /// Running input and output of one process object.
    case process(AudioObjectID)
}

/// CoreAudio property listener blocks delivered on one private queue, in groups.
/// Not thread-safe: use it only from `queue`.
///
/// Removal never runs on `queue`. The calls that own `queue` remove listeners from inside it
/// (a listener's own handler, `queue.sync` in `stopEvents`); if the HAL's
/// `AudioObjectRemovePropertyListenerBlock` waited for blocks in flight on that queue, that
/// would wait on itself. So the blocks are handed to `removalQueue` and removed there, in
/// order. A handler that still fires meanwhile finds its probe stopped (or its object gone) and
/// does nothing.
final class CoreAudioListeners {
    let queue: DispatchQueue
    /// Where removals run; never `queue`.
    let removalQueue: DispatchQueue
    typealias Registration = (object: AudioObjectID, address: AudioObjectPropertyAddress,
                              block: AudioObjectPropertyListenerBlock)

    /// The HAL calls, injectable so tests never register a real listener.
    struct HAL: Sendable {
        var add: @Sendable (AudioObjectID, AudioObjectPropertyAddress, DispatchQueue,
                            @escaping AudioObjectPropertyListenerBlock) -> Bool
        var remove: @Sendable (AudioObjectID, AudioObjectPropertyAddress, DispatchQueue,
                               @escaping AudioObjectPropertyListenerBlock) -> Void

        static let live = HAL(
            add: { object, address, queue, block in
                var address = address
                return AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr
            },
            remove: { object, address, queue, block in
                var address = address
                AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            })
    }

    private let hal: HAL
    private var registrations: [AudioListenerKey: [Registration]] = [:]

    /// One serial queue for every removal in the app.
    static let sharedRemovalQueue = DispatchQueue(label: "qalm.sensors.audio.unlisten", qos: .utility)

    init(queue: DispatchQueue, removalQueue: DispatchQueue = CoreAudioListeners.sharedRemovalQueue,
         hal: HAL = .live) {
        precondition(queue !== removalQueue, "removal must never run on the delivery queue")
        self.queue = queue
        self.removalQueue = removalQueue
        self.hal = hal
    }

    func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeWildcard,
             key: AudioListenerKey = .system,
             handler: @escaping @Sendable () -> Void) {
        let address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementWildcard)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if hal.add(object, address, queue, block) {
            registrations[key, default: []].append((object, address, block))
        }
    }

    /// Removes every listener of one group.
    func remove(_ key: AudioListenerKey) {
        guard let gone = registrations.removeValue(forKey: key) else { return }
        remove(gone)
    }

    func removeAll() {
        let gone = registrations.values.flatMap { $0 }
        registrations.removeAll()
        remove(gone)
    }

    private func remove(_ gone: [Registration]) {
        guard !gone.isEmpty else { return }
        let box = RemovalBatch(gone)
        let (queue, hal) = (queue, hal)
        removalQueue.async {
            for (object, address, block) in box.registrations {
                hal.remove(object, address, queue, block)
            }
        }
    }

    /// The blocks are immutable once registered; only the removal queue reads them.
    private final class RemovalBatch: @unchecked Sendable {
        let registrations: [Registration]
        init(_ registrations: [Registration]) { self.registrations = registrations }
    }
}
