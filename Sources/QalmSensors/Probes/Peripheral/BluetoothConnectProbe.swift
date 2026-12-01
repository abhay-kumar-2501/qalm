import CoreAudio
import Foundation
import QalmCore

/// Bluetooth connect and disconnect events (spec 4.5): a CoreAudio device-list listener
/// (`kAudioHardwarePropertyDevices`) filtered to Bluetooth transports. Event-only: `sample()`
/// returns nothing. IOBluetooth is not used, so a Bluetooth device that does not expose an audio
/// device (a keyboard, a mouse) produces no event here.
final class BluetoothConnectProbe: SensorProbe, @unchecked Sendable {
    static let id = "bluetooth.connectEvents"
    static let isUndocumented = false
    static let title = "Bluetooth connect events (CoreAudio device list)"
    static let metricIDs: [MetricID] = ["bluetooth.connectEvents"]

    var hasEvents: Bool { true }

    private let queue = DispatchQueue(label: "qalm.sensors.bluetooth.connect")
    private lazy var listeners = CoreAudioListeners(queue: queue)
    private var known: [String: String] = [:]
    private var emit: (@Sendable ([MetricReading]) -> Void)?

    func discover() -> [MetricDescriptor] {
        [.leaf("bluetooth.connectEvents", "Bluetooth connections", short: "BTC", unit: .none,
               source: .publicAPI("kAudioHardwarePropertyDevices, transport 'blue'"), maxDemand: .event,
               identifying: true,
               note: "Only Bluetooth devices that appear as audio devices (headphones, speakers)")]
    }

    func sample() -> [MetricReading] { [] }

    // MARK: Pure diff

    /// Devices keyed by UID with their names. "connected: X" for new keys, "disconnected: Y" for
    /// vanished ones; connects first, each group sorted by name.
    static func events(old: [String: String], new: [String: String]) -> [String] {
        let added = new.filter { old[$0.key] == nil }.map(\.value).sorted()
        let removed = old.filter { new[$0.key] == nil }.map(\.value).sorted()
        return added.map { "connected: \($0)" } + removed.map { "disconnected: \($0)" }
    }

    static func bluetoothTransport(_ code: UInt32) -> Bool {
        let fourCC = FourCC.string(code)
        return fourCC == "blue" || fourCC == "blea"
    }

    /// UID to name of every Bluetooth audio device right now.
    static func currentDevices() -> [String: String] {
        var out: [String: String] = [:]
        for device in CoreAudioRead.allDevices() {
            guard let code = CoreAudioRead.transport(device), bluetoothTransport(code),
                  let uid = CoreAudioRead.string(device, kAudioDevicePropertyDeviceUID) else { continue }
            out[uid] = CoreAudioRead.string(device, kAudioObjectPropertyName) ?? "Bluetooth device"
        }
        return out
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        queue.sync {
            self.emit = emit
            known = Self.currentDevices()
            listeners.add(CoreAudioRead.system, kAudioHardwarePropertyDevices) { [weak self] in self?.devicesChanged() }
        }
    }

    func stopEvents() {
        queue.sync {
            listeners.removeAll()
            emit = nil
        }
    }

    /// Runs on `queue`.
    private func devicesChanged() {
        guard let emit else { return }
        let now = Self.currentDevices()
        let events = Self.events(old: known, new: now)
        known = now
        guard !events.isEmpty else { return }
        emit(events.map { .text("bluetooth.connectEvents", $0) })
    }
}
