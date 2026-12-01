// Probe: Force Touch trackpad. Public NSEvent pressure (P) needs a window and real presses; MultitouchSupport (X) gives raw per-finger data.
// Nobody is touching the trackpad during automated runs, so this only verifies that the APIs load and respond.
// Run: swift trackpad.swift   (shows a small window for 3 s; press on the trackpad over it to see NSEvent pressure)
import AppKit

print("== MultitouchSupport (X) ==")
let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
typealias DevBool = @convention(c) (UnsafeMutableRawPointer) -> Bool
typealias DevDims = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
typealias DevFamily = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> Int32
// Contact frame callback: (device, touches*, numTouches, timestamp, frame) -> int
typealias FrameCB = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
typealias Register = @convention(c) (UnsafeMutableRawPointer, FrameCB) -> Void
typealias StartStop = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
func f<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
var frames = 0
if h != nil, let list = f("MTDeviceCreateList", CreateList.self)?()?.takeRetainedValue() as? [AnyObject] {
    print("  devices:", list.count)
    for d in list {
        let dev = Unmanaged.passUnretained(d).toOpaque()
        var w: Int32 = 0, hh: Int32 = 0, fam: Int32 = 0
        _ = f("MTDeviceGetSensorSurfaceDimensions", DevDims.self)?(dev, &w, &hh)
        _ = f("MTDeviceGetFamilyID", DevFamily.self)?(dev, &fam)
        print("  builtIn=\(f("MTDeviceIsBuiltIn", DevBool.self)?(dev) ?? false) surface=\(Double(w) / 100)x\(Double(hh) / 100) mm familyID=\(fam) supportsForce=\((f("MTDeviceSupportsForce", DevBool.self).map { String($0(dev)) } ?? "sym missing")) isRunning=\(f("MTDeviceIsRunning", DevBool.self)?(dev) ?? false)")
        if let reg = f("MTRegisterContactFrameCallback", Register.self), let start = f("MTDeviceStart", StartStop.self) {
            reg(dev, { _, _, n, _, _ in frames += 1; return 0 })
            print("  MTDeviceStart ->", start(dev, 0))
        }
    }
} else { print("  MultitouchSupport unavailable") }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
final class PressureView: NSView {
    override func pressureChange(with e: NSEvent) { print(String(format: "  NSEvent pressure=%.3f stage=%d stageTransition=%.3f", e.pressure, e.stage, e.stageTransition)) }
}
let win = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
win.title = "MACE trackpad probe (closes in 3 s)"
win.contentView = PressureView(); win.makeKeyAndOrderFront(nil)
print("== NSEvent (P) == pressure-configuration API present:", NSPressureConfiguration(pressureBehavior: .primaryGeneric).pressureBehavior.rawValue >= 0, " window shown")
DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
    print("  MultitouchSupport contact frames received in 3 s:", frames, "(0 expected when nobody touches the trackpad)")
    if h != nil, let list = f("MTDeviceCreateList", CreateList.self)?()?.takeRetainedValue() as? [AnyObject], let stop = f("MTDeviceStop", StartStop.self) {
        for d in list { _ = stop(Unmanaged.passUnretained(d).toOpaque(), 0) }
    }
    exit(0)
}
app.run()
