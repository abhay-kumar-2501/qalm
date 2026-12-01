// Probe: Bluetooth devices and batteries. IOBluetooth (P, needs Bluetooth TCC), IORegistry BatteryPercent (U), private IOBluetoothDevice battery selectors (X-ish).
// Run: swift bluetooth.swift
import Foundation
import IOBluetooth
import IOKit

if CommandLine.arguments.contains("--iobluetooth") {  // off by default: without NSBluetoothAlwaysUsageDescription TCC kills the process (verified)
print("== IOBluetoothHostController (P) == powerState:", IOBluetoothHostController.default()?.powerState.rawValue ?? -1, "(1 = on)")
let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
print("== IOBluetoothDevice.pairedDevices (P): \(paired.count) ==")
for d in paired {
    var line = "  name=<\(d.name?.count ?? 0) chars> connected=\(d.isConnected()) class=\(d.classOfDevice) major=\(d.deviceClassMajor) minor=\(d.deviceClassMinor)"
    for sel in ["batteryPercentSingle", "batteryPercentLeft", "batteryPercentRight", "batteryPercentCase", "batteryPercentCombined"] {  // undocumented selectors
        let s = NSSelectorFromString(sel)
        if d.responds(to: s) { typealias F = @convention(c) (AnyObject, Selector) -> UInt8; line += " \(sel)=\(unsafeBitCast(d.method(for: s), to: F.self)(d, s))" }
    }
    print(line)
}
}
print("== IORegistry BatteryPercent (U): Apple HID accessories ==")
var it2: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &it2)
var n = 0
while case let s = IOIteratorNext(it2), s != 0 {
    let pct = IORegistryEntryCreateCFProperty(s, "BatteryPercent" as CFString, nil, 0)?.takeRetainedValue()
    let prod = IORegistryEntryCreateCFProperty(s, "Product" as CFString, nil, 0)?.takeRetainedValue()
    print("  \(prod ?? "?" as Any) BatteryPercent=\(pct ?? "nil" as Any)"); n += 1
}
print("  AppleDeviceManagementHIDEventService count:", n)
