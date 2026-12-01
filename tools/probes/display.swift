// Probe: built-in display brightness (0-1 and nits), refresh, EDR, color profile, True Tone, Night Shift, ALS. Read-only.
// Run: swift display.swift
import AppKit
import IOKit
import CoreGraphics

let app = NSApplication.shared  // needed for NSScreen to be populated
print("== NSScreen (P) ==")
for s in NSScreen.screens {
    let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
    print("  \(s.localizedName) id=\(id) builtin=\(CGDisplayIsBuiltin(id) != 0) frame=\(s.frame) backingScale=\(s.backingScaleFactor)")
    print("    maximumFramesPerSecond=\(s.maximumFramesPerSecond) minimumRefreshInterval=\(s.minimumRefreshInterval) maximumRefreshInterval=\(s.maximumRefreshInterval) displayUpdateGranularity=\(s.displayUpdateGranularity)")
    print("    EDR current=\(s.maximumExtendedDynamicRangeColorComponentValue) potential=\(s.maximumPotentialExtendedDynamicRangeColorComponentValue) reference=\(s.maximumReferenceExtendedDynamicRangeColorComponentValue)")
    print("    colorSpace=\(s.colorSpace?.localizedName ?? "?") ICC bytes=\(s.colorSpace?.iccProfileData?.count ?? 0)")
    if let m = CGDisplayCopyDisplayMode(id) {
        print("    CGDisplayMode \(m.width)x\(m.height) pixels \(m.pixelWidth)x\(m.pixelHeight) refresh=\(m.refreshRate) Hz")
    }
    let mm = CGDisplayScreenSize(id); print(String(format: "    physical size %.1f x %.1f mm", mm.width, mm.height))
    print("    vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id)) (serial omitted)")
}
let main = CGMainDisplayID()

print("== DisplayServices brightness (X) ==")
if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW) {
    typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias CanB = @convention(c) (CGDirectDisplayID) -> Bool
    if let f = dlsym(h, "DisplayServicesGetBrightness") {
        var b: Float = -1; let r = unsafeBitCast(f, to: GetB.self)(main, &b); print("  DisplayServicesGetBrightness ->", r, b)
    }
    if let f = dlsym(h, "DisplayServicesCanChangeBrightness") { print("  DisplayServicesCanChangeBrightness ->", unsafeBitCast(f, to: CanB.self)(main)) }
    if let f = dlsym(h, "DisplayServicesHasAmbientLightCompensation") { print("  HasAmbientLightCompensation ->", unsafeBitCast(f, to: CanB.self)(main)) }
    if let f = dlsym(h, "DisplayServicesAmbientLightCompensationEnabled") { print("  AmbientLightCompensationEnabled (auto-brightness) ->", unsafeBitCast(f, to: CanB.self)(main)) }
} else { print("  dlopen failed") }
if let h = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW), let f = dlsym(h, "CoreDisplay_Display_GetUserBrightness") {
    typealias F = @convention(c) (CGDirectDisplayID) -> Double
    print("  CoreDisplay_Display_GetUserBrightness ->", unsafeBitCast(f, to: F.self)(main))
}

print("== IOMobileFramebuffer nits (U) ==")
var it: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &it)
while case let s = IOIteratorNext(it), s != 0 {
    func fx(_ k: String) -> Double? { (IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() as? NSNumber).map { $0.doubleValue / 65536 } }
    guard let cap = fx("BLNitsCap") else { continue }  // only the built-in panel's framebuffer carries this
    print(String(format: "  IOMFBBrightnessLevel = %.1f nits (16.16 fixed point)", fx("IOMFBBrightnessLevel") ?? -1))
    print(String(format: "  BLNitsCap = %.1f  RTPLCBLNitsCap = %.1f  IOMFBIndicatorNitsCap = %.1f  Brightness_Scale = %.3f  AmbientBrightness = %.1f",
                 cap, fx("RTPLCBLNitsCap") ?? -1, fx("IOMFBIndicatorNitsCap") ?? -1, fx("Brightness_Scale") ?? -1, fx("AmbientBrightness") ?? -1))
}
print("== Ambient light sensor (U) ==")
var it2: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUVD6286"), &it2)
while case let s = IOIteratorNext(it2), s != 0 {
    print("  AppleSPUVD6286 CurrentLux =", IORegistryEntryCreateCFProperty(s, "CurrentLux" as CFString, nil, 0)?.takeRetainedValue() ?? "nil")
}

print("== CoreBrightness: True Tone & Night Shift (X) ==")
dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
if let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type {
    let tt = cls.init()
    for sel in ["supported", "available", "enabled"] {
        let s = NSSelectorFromString(sel)
        if tt.responds(to: s) {
            typealias F = @convention(c) (AnyObject, Selector) -> Bool
            print("  CBTrueToneClient.\(sel) =", unsafeBitCast(tt.method(for: s), to: F.self)(tt, s))
        }
    }
} else { print("  CBTrueToneClient not found") }
if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
    let bl = cls.init()
    let s = NSSelectorFromString("getBlueLightStatus:")
    if bl.responds(to: s) {
        // struct { BOOL active; BOOL enabled; BOOL sunSchedulePermitted; int mode; {{int h,m},{int h,m}} schedule; unsigned long long disableFlags; BOOL available; }
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8); buf.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        typealias F = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let ok = unsafeBitCast(bl.method(for: s), to: F.self)(bl, s, buf)
        let b = buf.assumingMemoryBound(to: UInt8.self)
        let mode = buf.load(fromByteOffset: 4, as: Int32.self)
        let sch = (0..<4).map { buf.load(fromByteOffset: 8 + $0 * 4, as: Int32.self) }
        print("  CBBlueLightClient.getBlueLightStatus ok=\(ok) active=\(b[0]) enabled=\(b[1]) sunSchedulePermitted=\(b[2]) mode=\(mode) (0 off,1 sunset,2 custom) schedule=\(sch[0]):\(sch[1])->\(sch[2]):\(sch[3]) available=\(b[32])")
    }
    let st = NSSelectorFromString("getStrength:")
    if bl.responds(to: st) {
        var f: Float = -1; typealias F = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Float>) -> Bool
        _ = unsafeBitCast(bl.method(for: st), to: F.self)(bl, st, &f); print("  Night Shift strength =", f)
    }
} else { print("  CBBlueLightClient not found") }
