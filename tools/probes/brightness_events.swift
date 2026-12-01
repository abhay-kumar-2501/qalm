// Probe: brightness change notification (V2-SPEC open point 3). Read-only: registers for the
// DisplayServices brightness-change callback and polls the slider and the framebuffer nits once a
// second. Nothing is set. Callbacks fire only when brightness changes (keys, slider or an
// auto-brightness ramp), so run it while auto-brightness is on or press the brightness keys.
// Also prints slider/nits pairs for checking the 500 × slider^2.2 fallback (open point 12).
// Run: swift brightness_events.swift [seconds]
//
// Signatures (disassembly, macOS 26.5.2):
//   DisplayServicesRegisterForBrightnessChangeNotifications(display, observer, callback) -> int32 (0)
//   callback is CFNotificationCallback-shaped: (NULL center, observer, name "DisplayServicesBrightness",
//   NULL object, userInfo {value = <slider as string>}), called on a private dispatch queue.
//   DisplayServicesAmbientLightCompensationEnabled(display, bool *out) -> int32 (0 = success).
import CoreGraphics
import Foundation
import IOKit

setbuf(stdout, nil)
guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) else {
    print("DisplayServices unavailable")
    exit(1)
}
typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias BoolOut = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
typealias Callback = @convention(c) (CFNotificationCenter?, UnsafeMutableRawPointer?, CFString?, UnsafeRawPointer?, CFDictionary?) -> Void
typealias Register = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?, Callback) -> Int32
func sym<T>(_ name: String, _ type: T.Type) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: type) } }
guard let get = sym("DisplayServicesGetBrightness", GetB.self),
      let auto = sym("DisplayServicesAmbientLightCompensationEnabled", BoolOut.self),
      let register = sym("DisplayServicesRegisterForBrightnessChangeNotifications", Register.self) else {
    print("symbols missing")
    exit(1)
}
let display = CGMainDisplayID()

func nits() -> Double? {
    let entry = IOServiceGetMatchingService(kIOMainPortDefault, ["IOPropertyExistsMatch": "BLNitsCap"] as CFDictionary)
    defer { IOObjectRelease(entry) }
    let raw = IORegistryEntryCreateCFProperty(entry, "IOMFBBrightnessLevel" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber
    return raw.map { $0.doubleValue / 65536 }
}

var slider: Float = 0
_ = get(display, &slider)
var autoOn = false
let autoStatus = auto(display, &autoOn)
print("start slider=\(slider) auto=\(autoOn) (status \(autoStatus)) nits=\(nits() ?? -1)")
let status = register(display, UnsafeMutableRawPointer(bitPattern: 0x1), { _, _, name, _, info in
    let value = (info as NSDictionary?)?["value"] ?? "-"
    print("CALLBACK \(name as String? ?? "nil") value=\(value) main=\(Thread.isMainThread)")
})
print("register ->", status)
let seconds = Int(CommandLine.arguments.dropFirst().first ?? "60") ?? 60
var last = slider
for second in 0..<seconds {
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    var now: Float = 0
    _ = get(display, &now)
    if now != last || second % 10 == 0 {
        let fallback = 500 * pow(Double(now), 2.2)
        print("t=\(second) slider=\(now) nits=\(nits() ?? -1) fallback=\(fallback)")
        last = now
    }
}
