import CoreMediaIO
import Foundation
import QalmCore

/// Whether any camera is running, the same signal as the green dot (spec 4.5, class P). CoreMediaIO
/// `kCMIODevicePropertyDeviceIsRunningSomewhere` with `CMIOObjectAddPropertyListenerBlock` on every
/// camera and on the device list. No camera permission is needed to query. Read-only.
final class CameraProbe: SensorProbe, @unchecked Sendable {
    static let id = "camera.coremediaio"
    static let isUndocumented = false
    static let title = "Camera in use (CoreMediaIO)"
    static let metricIDs: [MetricID] = ["camera.inUse"]

    var hasEvents: Bool { true }

    private let queue = DispatchQueue(label: "qalm.sensors.camera.listeners")
    private var registrations: [(CMIOObjectID, CMIOObjectPropertyAddress, CMIOObjectPropertyListenerBlock)] = []
    private var emit: (@Sendable ([MetricReading]) -> Void)?

    func discover() -> [MetricDescriptor] {
        // A Mac without any camera has nothing to report; one appearing later is found when the
        // hub rediscovers on Core's hardware-change hook.
        guard !Self.devices().isEmpty else { return [] }
        return [
            .leaf("camera.inUse", "Camera in use", short: "CAM", unit: .none,
                  source: .publicAPI("kCMIODevicePropertyDeviceIsRunningSomewhere"), maxDemand: .event),
        ]
    }

    func sample() -> [MetricReading] {
        [.flag("camera.inUse", Self.anyRunning())]
    }

    // MARK: Reads

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func devices() -> [CMIOObjectID] {
        var address = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }

    static func isRunning(_ device: CMIOObjectID) -> Bool {
        var address = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        guard CMIOObjectHasProperty(device, &address) else { return false }
        var value: UInt32 = 0
        var used: UInt32 = 0
        let status = CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
        return status == 0 && value != 0
    }

    static func anyRunning() -> Bool { devices().contains(where: isRunning) }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        queue.sync {
            self.emit = emit
            register()
        }
    }

    func stopEvents() {
        queue.sync {
            removeAll()
            emit = nil
        }
    }

    /// On `queue`: listen on the device list and on every camera.
    private func register() {
        removeAll()
        let handler: @Sendable () -> Void = { [weak self] in self?.handleChange() }
        add(CMIOObjectID(kCMIOObjectSystemObject), Self.address(kCMIOHardwarePropertyDevices), handler)
        for device in Self.devices() {
            add(device, Self.address(kCMIODevicePropertyDeviceIsRunningSomewhere), handler)
        }
    }

    private func add(_ object: CMIOObjectID, _ address: CMIOObjectPropertyAddress, _ handler: @escaping @Sendable () -> Void) {
        var address = address
        let block: CMIOObjectPropertyListenerBlock = { _, _ in handler() }
        if CMIOObjectAddPropertyListenerBlock(object, &address, queue, block) == 0 {
            registrations.append((object, address, block))
        }
    }

    private func removeAll() {
        for (object, address, block) in registrations {
            var address = address
            CMIOObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
        registrations.removeAll()
    }

    private func handleChange() {
        guard let emit else { return }
        register()   // the camera list may have changed
        emit(sample())
    }
}
