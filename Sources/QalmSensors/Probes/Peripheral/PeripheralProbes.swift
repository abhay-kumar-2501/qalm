import Foundation
import QalmCore

/// The Peripheral probe group. Every factory here is listed in `ProbeRegistry.all`.
/// Hidden on purpose: `bluetooth.device.rssi` and `bluetooth.ioBluetooth` (IOBluetooth is never
/// touched), `bluetooth.hid.battery` (no Magic accessory connected, unverified) and `usb.devices`
/// (no USB device connected, unverified).
enum PeripheralProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(BluetoothProbe.self) { _ in BluetoothProbe() },
        ProbeFactory(BluetoothConnectProbe.self) { _ in BluetoothConnectProbe() },
    ]
}
