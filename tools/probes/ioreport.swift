// Probe: IOReport (X, private libIOReport.dylib) for CPU/GPU/ANE energy and P-state residency. No root.
// Run: swift ioreport.swift
import Foundation

let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW)
guard h != nil else { print("dlopen failed:", String(cString: dlerror())); exit(1) }
func sym<T>(_ n: String, _ t: T.Type) -> T { unsafeBitCast(dlsym(h, n)!, to: t) }

typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
typealias MergeChannels = @convention(c) (CFMutableDictionary, CFMutableDictionary, CFTypeRef?) -> Void
typealias CreateSubscription = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
typealias GetStr = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
typealias GetInt = @convention(c) (CFDictionary, Int32) -> Int64
typealias GetCount = @convention(c) (CFDictionary) -> Int32
typealias GetStateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
typealias GetResidency = @convention(c) (CFDictionary, Int32) -> Int64
typealias GetFormat = @convention(c) (CFDictionary) -> UInt8

let copyGroup = sym("IOReportCopyChannelsInGroup", CopyChannelsInGroup.self)
let merge = sym("IOReportMergeChannels", MergeChannels.self)
let subscribe = sym("IOReportCreateSubscription", CreateSubscription.self)
let samples = sym("IOReportCreateSamples", CreateSamples.self)
let delta = sym("IOReportCreateSamplesDelta", CreateSamplesDelta.self)
let groupOf = sym("IOReportChannelGetGroup", GetStr.self)
let subgroupOf = sym("IOReportChannelGetSubGroup", GetStr.self)
let nameOf = sym("IOReportChannelGetChannelName", GetStr.self)
let unitOf = sym("IOReportChannelGetUnitLabel", GetStr.self)
let simpleInt = sym("IOReportSimpleGetIntegerValue", GetInt.self)
let stateCount = sym("IOReportStateGetCount", GetCount.self)
let stateName = sym("IOReportStateGetNameForIndex", GetStateName.self)
let stateRes = sym("IOReportStateGetResidency", GetResidency.self)
let format = sym("IOReportChannelGetFormat", GetFormat.self)

let chans = copyGroup("Energy Model" as CFString, nil, 0, 0, 0)!.takeRetainedValue()
for g in ["CPU Core Performance States", "GPU Performance States"] {  // groups under "CPU Stats" / "GPU Stats"
    let parent = g.hasPrefix("CPU") ? "CPU Stats" : "GPU Stats"
    if let c = copyGroup(parent as CFString, g as CFString, 0, 0, 0)?.takeRetainedValue() { merge(chans, c, nil) }
}
var subbed: Unmanaged<CFMutableDictionary>?
guard let sub = subscribe(nil, chans, &subbed, 0, nil) else { print("subscription failed"); exit(1) }
let subChans = subbed!.takeRetainedValue()
let s1 = samples(sub, subChans, nil)!.takeRetainedValue()
let interval = 1.0
Thread.sleep(forTimeInterval: interval)
let s2 = samples(sub, subChans, nil)!.takeRetainedValue()
let d = delta(s1, s2, nil)!.takeRetainedValue() as NSDictionary
let items = d["IOReportChannels"] as! [CFDictionary]
print("IOReport channels sampled:", items.count)
var energy: [(String, Double)] = []
for ch in items {
    let g = groupOf(ch)?.takeUnretainedValue() as String? ?? ""
    let n = nameOf(ch)?.takeUnretainedValue() as String? ?? ""
    if g == "Energy Model" {
        let unit = (unitOf(ch)?.takeUnretainedValue() as String? ?? "").trimmingCharacters(in: .whitespaces)
        let v = Double(simpleInt(ch, 0))
        let joules = unit == "nJ" ? v / 1e9 : unit == "uJ" ? v / 1e6 : unit == "mJ" ? v / 1e3 : v
        if v > 0 { energy.append(("\(n) [\(unit)]", joules / interval)) }
    } else if format(ch) == 2 {  // state channel: residency per P-state
        let sg = subgroupOf(ch)?.takeUnretainedValue() as String? ?? ""
        var total: Int64 = 0, parts: [String] = []
        for i in 0..<stateCount(ch) { let r = stateRes(ch, i); total += r; if r > 0 { parts.append("\(stateName(ch, i)!.takeUnretainedValue()):\(r)") } }
        if total > 0, n.contains("CPU") || n.hasPrefix("GPU") || n.contains("ECPU") || n.contains("PCPU") {
            print("  [\(sg)] \(n): \(parts.prefix(12).joined(separator: " "))")
        }
    }
}
print("== Energy Model, watts over \(interval)s ==")
for (n, w) in energy.sorted(by: { $0.1 > $1.1 }).prefix(25) { print(String(format: "  %-40@ %8.3f W", n as NSString, w)) }
