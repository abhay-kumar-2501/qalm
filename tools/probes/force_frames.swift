// Probe: the MultitouchSupport contact-frame stream behind `LiveTrackpadForce` (X class).
// Checks that the symbols resolve, that one built-in force-capable device exists, that
// MTDeviceStart/MTDeviceStop return 0, how many frames arrive while the stream runs, and that no
// frame arrives after MTDeviceStop + MTUnregisterContactFrameCallback.
// With a finger on the trackpad it also prints each contact's fields using the 96-byte layout
// (OpenMultitouchSupport `MTTouch`, macOS 14-26), so the day-1 force spike can check pressure.
// Run: swift tools/probes/force_frames.swift [seconds]   (default 3; touch the pad to see frames)
import Foundation

let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 3 : 3
guard let h = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { print("dlopen failed"); exit(1) }

typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
typealias DevBool = @convention(c) (UnsafeMutableRawPointer) -> Bool
typealias FrameCB = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
typealias Register = @convention(c) (UnsafeMutableRawPointer, FrameCB) -> Void
typealias StartStop = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }

let names = ["MTDeviceCreateList", "MTDeviceIsBuiltIn", "MTDeviceSupportsForce", "MTRegisterContactFrameCallback",
             "MTUnregisterContactFrameCallback", "MTDeviceStart", "MTDeviceStop"]
for n in names { print("  \(n):", dlsym(h, n) != nil ? "resolved" : "MISSING") }

guard let createList = sym("MTDeviceCreateList", CreateList.self), let isBuiltIn = sym("MTDeviceIsBuiltIn", DevBool.self),
      let supportsForce = sym("MTDeviceSupportsForce", DevBool.self),
      let register = sym("MTRegisterContactFrameCallback", Register.self),
      let start = sym("MTDeviceStart", StartStop.self), let stop = sym("MTDeviceStop", StartStop.self) else { exit(1) }
let unregister = sym("MTUnregisterContactFrameCallback", Register.self)

guard let list = createList()?.takeRetainedValue() else { print("no device list"); exit(1) }
var device: UnsafeMutableRawPointer?
var builtInForce = 0
for i in 0..<CFArrayGetCount(list) {
    guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
    let d = UnsafeMutableRawPointer(mutating: raw)
    let b = isBuiltIn(d), f = supportsForce(d)
    print("  device \(i): builtIn=\(b) supportsForce=\(f)")
    if b && f { builtInForce += 1; if device == nil { device = d } }
}
print("  built-in force-capable devices:", builtInForce)
guard let device else { exit(1) }

nonisolated(unsafe) var frames = 0
nonisolated(unsafe) var printed = 0
let callback: FrameCB = { _, touches, count, timestamp, frame in
    frames += 1
    if count > 0, let touches, printed < 40 {
        printed += 1
        if printed == 1 {
            let bytes = UnsafeRawBufferPointer(start: touches, count: Int(count) * 96)
            print("  first touched frame, raw bytes (stride 96):", bytes.map { String(format: "%02x", $0) }.joined())
        }
        for c in 0..<Int(count) {
            let b = UnsafeRawPointer(touches) + c * 96
            func f(_ o: Int) -> Float { b.loadUnaligned(fromByteOffset: o, as: Float.self) }
            func i(_ o: Int) -> Int32 { b.loadUnaligned(fromByteOffset: o, as: Int32.self) }
            print(String(format: "  frame %d t=%.3f n=%d [%d] id=%d state=%d finger=%d pos=(%.3f,%.3f) zTotal=%.3f pressure=%.2f angle=%.2f axes=%.2f/%.2f density=%.3f",
                         frame, timestamp, count, c, i(16), i(20), i(24), f(32), f(36), f(48), f(52), f(56), f(60), f(64), f(92)))
        }
    }
    return 0
}
register(device, callback)
print("  MTDeviceStart ->", start(device, 0))
Thread.sleep(forTimeInterval: seconds)
print("  frames while running (\(seconds) s):", frames, "(0 expected when nobody touches the trackpad)")
print("  MTDeviceStop ->", stop(device, 0))
unregister?(device, callback)
let afterStop = frames
Thread.sleep(forTimeInterval: 2)
print("  frames in 2 s after stop:", frames - afterStop, "(must be 0)")
