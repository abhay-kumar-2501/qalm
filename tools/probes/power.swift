// Probe: battery and power. Read-only. Run: swift power.swift
import Foundation
import IOKit
import IOKit.ps

print("== IOPowerSources (P) ==")
let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
let list = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
for ps in list {
    if let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] {
        for (k, v) in d.sorted(by: { $0.key < $1.key }) where k != "Hardware Serial Number" { print("  \(k) = \(v)") }
    }
}
print("  IOPSGetTimeRemainingEstimate =", IOPSGetTimeRemainingEstimate())
if let ad = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
    print("  AdapterDetails:", ad.filter { $0.key != "SerialString" })
}

print("== AppleSmartBattery registry (U) ==")
let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
var props: Unmanaged<CFMutableDictionary>?
IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0)
let p = props!.takeRetainedValue() as! [String: Any]
let keys = ["CurrentCapacity","MaxCapacity","AppleRawCurrentCapacity","AppleRawMaxCapacity","NominalChargeCapacity","DesignCapacity",
            "CycleCount","DesignCycleCount9C","Temperature","VirtualTemperature","Voltage","Amperage","InstantAmperage","IsCharging",
            "ExternalConnected","FullyCharged","TimeRemaining","AvgTimeToFull","AvgTimeToEmpty","DeviceName","Manufacturer","BatteryCellDisconnectCount",
            "PermanentFailureStatus","ChargerData","PowerTelemetryData"]
for k in keys { if let v = p[k] { print("  \(k) = \(v)") } }
if let bd = p["BatteryData"] as? [String: Any] {
    for k in ["CellVoltage","StateOfCharge","Qmax","DesignCapacity","CycleCount","Voltage","Temperature","LifetimeData","ChemID","WeightedRa","MaximumTemperature","MinimumTemperature"] {
        if let v = bd[k] { print("  BatteryData.\(k) = \(v)") }
    }
    print("  BatteryData keys:", bd.keys.sorted().joined(separator: ","))
}
if let ad = p["AdapterDetails"] as? [String: Any] { print("  AdapterDetails =", ad.filter { $0.key != "SerialString" }) }
let v = Double(p["Voltage"] as? Int ?? 0) / 1000, a = Double(p["Amperage"] as? Int ?? 0) / 1000
print(String(format: "  derived battery power V*I = %.2f W (positive = charging)", v * a))
print(String(format: "  health = %.1f%% (AppleRawMaxCapacity/DesignCapacity)", Double(p["AppleRawMaxCapacity"] as? Int ?? 0) / Double(p["DesignCapacity"] as? Int ?? 1) * 100))
if let t = p["PowerTelemetryData"] as? [String: Any] {
    print("  SystemPowerIn (mW) =", t["SystemPowerIn"] ?? "-", " SystemLoad (mW) =", t["SystemLoad"] ?? "-", " BatteryPower (mW) =", t["BatteryPower"] ?? "-")
}
print("  all top-level keys:", p.keys.sorted().joined(separator: ","))
print("== ProcessInfo (P) ==  lowPowerMode =", ProcessInfo.processInfo.isLowPowerModeEnabled, " thermalState =", ProcessInfo.processInfo.thermalState.rawValue)
