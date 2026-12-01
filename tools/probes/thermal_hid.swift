// Probe: temperature / voltage / current sensors via IOHIDEventSystemClient (U: public IOKit symbols, undocumented in Swift headers).
// Read-only. Run: swift thermal_hid.swift
import Foundation
import IOKit
import IOKit.hid

// These are exported by IOKit.framework but not declared in the public headers; declare them ourselves.
@_silgen_name("IOHIDEventSystemClientCreate") func IOHIDEventSystemClientCreate(_ a: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching") func IOHIDEventSystemClientSetMatching(_ c: AnyObject, _ m: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices") func IOHIDEventSystemClientCopyServices(_ c: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty") func IOHIDServiceClientCopyProperty(_ s: AnyObject, _ k: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDServiceClientCopyEvent") func IOHIDServiceClientCopyEvent(_ s: AnyObject, _ type: Int64, _ opts: Int32, _ ts: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue") func IOHIDEventGetFloatValue(_ e: AnyObject, _ field: Int32) -> Double

let kTemp: Int64 = 15, kPower: Int64 = 25  // kIOHIDEventTypeTemperature, kIOHIDEventTypePower
func field(_ t: Int64) -> Int32 { Int32(t << 16) }

func dump(page: Int, usage: Int, type: Int64, label: String) {
    guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { print("no client"); return }
    _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": page, "PrimaryUsage": usage] as CFDictionary)
    guard let services = IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] else { print("\(label): no services"); return }
    var rows: [(String, Double)] = []
    for s in services {
        let name = (IOHIDServiceClientCopyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String) ?? "?"
        if let e = IOHIDServiceClientCopyEvent(s, type, 0, 0)?.takeRetainedValue() {
            rows.append((name, IOHIDEventGetFloatValue(e, field(type))))
        } else { rows.append((name, .nan)) }
    }
    print("== \(label): \(rows.count) services ==")
    for (n, v) in rows.sorted(by: { $0.0 < $1.0 }) { print(String(format: "  %-34@ %8.2f", n as NSString, v)) }
}
// AppleVendor page 0xff00: usage 5 = temperature sensor, 2 = current, 3 = voltage
dump(page: 0xff00, usage: 5, type: kTemp, label: "Temperature (C)")
dump(page: 0xff08, usage: 2, type: kPower, label: "Current (A?) page 0xff08 usage 2")
dump(page: 0xff08, usage: 3, type: kPower, label: "Voltage (V?) page 0xff08 usage 3")
