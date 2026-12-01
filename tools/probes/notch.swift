// Probe: notch geometry and whether a borderless NSPanel can draw over/around the notch. Shows a red outline for 2 s, then exits.
// Run: swift notch.swift
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
let f = s.frame
print("screen frame (points):", f, " visibleFrame:", s.visibleFrame)
print("safeAreaInsets:", s.safeAreaInsets)
let l = s.auxiliaryTopLeftArea ?? .zero, r = s.auxiliaryTopRightArea ?? .zero
print("auxiliaryTopLeftArea:", l, " auxiliaryTopRightArea:", r)
let notch = NSRect(x: l.maxX, y: f.maxY - s.safeAreaInsets.top, width: r.minX - l.maxX, height: s.safeAreaInsets.top)
print("notch rect (AppKit coords, origin bottom-left):", notch)
print("notch rect (top-left origin): x=\(notch.minX) y=0 w=\(notch.width) h=\(notch.height); pixels: \(notch.width * s.backingScaleFactor)x\(notch.height * s.backingScaleFactor)")
print("menu bar height: NSStatusBar.system.thickness =", NSStatusBar.system.thickness, " frame.maxY - visibleFrame.maxY =", f.maxY - s.visibleFrame.maxY)

// Panel slightly larger than the notch, placed over it.
let rect = notch.insetBy(dx: -40, dy: 0).offsetBy(dx: 0, dy: -20).union(notch)
let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
p.level = .statusBar + 1   // above the menu bar; .screenSaver also works
p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
let v = NSView(frame: NSRect(origin: .zero, size: rect.size)); v.wantsLayer = true
v.layer?.borderColor = NSColor.systemRed.cgColor; v.layer?.borderWidth = 3; v.layer?.cornerRadius = 10
v.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.25).cgColor
p.contentView = v
p.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
    print("panel requested frame:", rect, " actual frame:", p.frame, " constrained:", p.frame != rect, " isVisible:", p.isVisible, " level:", p.level.rawValue)
    if let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(p.windowNumber)) as? [[String: Any]], let b = info.first?[kCGWindowBounds as String] {
        print("WindowServer bounds:", b, " onscreen:", info.first?[kCGWindowIsOnscreen as String] ?? "?")
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 2) { p.close(); print("closed"); exit(0) }
app.run()
