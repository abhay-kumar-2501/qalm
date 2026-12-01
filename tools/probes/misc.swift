// Probe: uptime, boot/sleep/wake, lid, keyboard backlight, camera in use, thermal pressure, Now Playing, serial presence. Read-only.
// Run: swift misc.swift
import Foundation
import IOKit
import CoreMediaIO
import AppKit
import notify

func tv(_ n: String) -> Date? { var t = timeval(); var s = MemoryLayout<timeval>.size; return sysctlbyname(n, &t, &s, nil, 0) == 0 && t.tv_sec > 0 ? Date(timeIntervalSince1970: TimeInterval(t.tv_sec)) : nil }
print("== Time (P) == uptime \(Int(ProcessInfo.processInfo.systemUptime)) s (excludes sleep)  boot=\(tv("kern.boottime")?.description ?? "-")  lastSleep=\(tv("kern.sleeptime")?.description ?? "-")  lastWake=\(tv("kern.waketime")?.description ?? "-")")
var s = 0; sysctlbyname("kern.wakereason", nil, &s, nil, 0); var b = [CChar](repeating: 0, count: max(s, 1)); sysctlbyname("kern.wakereason", &b, &s, nil, 0)
print("  kern.wakereason (U) =", String(cString: b))

let root = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IOPMrootDomain")
let rootSvc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
for k in ["AppleClamshellState", "AppleClamshellCausesSleep", "Last Sleep Reason", "Last Wake Reason", "SleepWakeUUID", "System Capabilities"] {
    print("  IOPMrootDomain \(k) (U) =", IORegistryEntryCreateCFProperty(rootSvc, k as CFString, nil, 0)?.takeRetainedValue() ?? "nil" as Any)
}
_ = root

print("== Thermal (P/notify) == ProcessInfo.thermalState =", ProcessInfo.processInfo.thermalState.rawValue, "(0 nominal..3 critical)")
var tok: Int32 = 0; var st: UInt64 = 0
if notify_register_check("com.apple.system.thermalpressurelevel", &tok) == 0 { notify_get_state(tok, &st); print("  notify com.apple.system.thermalpressurelevel =", st, "(0 nominal, 1 moderate, 2 heavy, 3 trapping, 4 sleeping)") }

print("== Keyboard backlight ==")
if let svc = Optional(IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("kbd-backlight"))), svc != 0 {
    print("  kbd-backlight node present (U); brightness is not a registry property")
}
dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
if let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
    let c = cls.init()
    typealias IDs = @convention(c) (AnyObject, Selector) -> NSArray?
    let sIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
    let ids = c.responds(to: sIDs) ? unsafeBitCast(c.method(for: sIDs), to: IDs.self)(c, sIDs) as? [NSNumber] ?? [] : []
    for id in ids {
        typealias B = @convention(c) (AnyObject, Selector, UInt64) -> Float
        typealias Q = @convention(c) (AnyObject, Selector, UInt64) -> Bool
        let sb = NSSelectorFromString("brightnessForKeyboard:"), sa = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:"), sd = NSSelectorFromString("isKeyboardBuiltIn:")
        print("  KeyboardBrightnessClient (X) id=\(id) brightness=\(unsafeBitCast(c.method(for: sb), to: B.self)(c, sb, id.uint64Value)) auto=\(unsafeBitCast(c.method(for: sa), to: Q.self)(c, sa, id.uint64Value)) builtIn=\(unsafeBitCast(c.method(for: sd), to: Q.self)(c, sd, id.uint64Value))")
    }
} else { print("  KeyboardBrightnessClient not found") }

print("== Camera in use (P: CoreMediaIO DeviceIsRunningSomewhere) ==")
var pa = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
var sz: UInt32 = 0; CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &pa, 0, nil, &sz)
var devs = [CMIODeviceID](repeating: 0, count: Int(sz) / 4); var used: UInt32 = 0
CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &pa, 0, nil, sz, &used, &devs)
for d in devs {
    var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    var r: UInt32 = 0; var u: UInt32 = 0
    CMIOObjectGetPropertyData(d, &a, 0, nil, 4, &u, &r)
    var na = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOObjectPropertyName), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    var name: Unmanaged<CFString>?; var nu: UInt32 = 0
    CMIOObjectGetPropertyData(d, &na, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &nu, &name)
    let n = name?.takeRetainedValue() as String? ?? "?"
    print("  \(n.contains("iPhone") ? "<Continuity Camera>" : n) runningSomewhere=\(r)")
}

print("== Serial number (U, sensitive) ==")
let plat = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
let serial = IORegistryEntryCreateCFProperty(plat, kIOPlatformSerialNumberKey as CFString, nil, 0)?.takeRetainedValue() as? String
print("  IOPlatformSerialNumber readable:", serial != nil, "length:", serial?.count ?? 0, "(value not printed)")

print("== Now Playing: MediaRemote (X) ==")
if let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
   let fn = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") {
    typealias F = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    let sem = DispatchSemaphore(value: 0)
    unsafeBitCast(fn, to: F.self)(DispatchQueue.global()) { info in
        let d = info as? [String: Any] ?? [:]
        print("  MRMediaRemoteGetNowPlayingInfo -> \(d.count) keys", d.isEmpty ? "(empty: nothing playing, or blocked for non-Apple clients on macOS 15.4+)" : d.keys.sorted().prefix(8).joined(separator: ","))
        sem.signal()
    }
    if sem.wait(timeout: .now() + 3) == .timedOut { print("  MRMediaRemoteGetNowPlayingInfo: no callback in 3 s") }
    if let fn2 = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
        typealias G = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
        let s2 = DispatchSemaphore(value: 0)
        unsafeBitCast(fn2, to: G.self)(DispatchQueue.global()) { p in print("  MRMediaRemoteGetNowPlayingApplicationIsPlaying ->", p); s2.signal() }
        _ = s2.wait(timeout: .now() + 3)
    }
}
