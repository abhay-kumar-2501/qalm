import AppKit
import Testing
@testable import QalmCore

/// Tests run on the user's own Mac: whatever a test presents, the window server must never draw
/// it. Every window here is really ordered in (AppKit state intact), and the window server's own
/// list of this process's on-screen windows is checked: each one is there at alpha 0.
@MainActor @Suite(.serialized) struct HeadlessWindowTests {
    /// The window server lists `window` on screen, and nothing of this process is drawn.
    private func expectOrderedInButInvisible(_ window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation) {
        // The window server lists a newly ordered window a moment later, longer on a loaded
        // runner: wait (bounded) for it to appear, checking nothing is ever drawn meanwhile.
        var alphas = Headless.onScreenWindowAlphas()
        let deadline = Date().addingTimeInterval(5)
        while alphas[window.windowNumber] == nil, Date() < deadline {
            #expect(alphas.filter { $0.value > 0 }.isEmpty, sourceLocation: sourceLocation)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            alphas = Headless.onScreenWindowAlphas()
        }
        #expect(window.isVisible, sourceLocation: sourceLocation)
        #expect(alphas[window.windowNumber] == 0, "window server alpha \(String(describing: alphas[window.windowNumber]))",
                sourceLocation: sourceLocation)
        let drawn = alphas.filter { $0.value > 0 }
        #expect(drawn.isEmpty, "windows drawn on the real screen: \(drawn)", sourceLocation: sourceLocation)
    }

    /// No screen (a session without a display): nothing can be drawn, so there is nothing to check.
    private var hasScreen: Bool {
        _ = NSApplication.shared
        return !NSScreen.screens.isEmpty
    }

    @Test func testProcessesAreHeadless() {
        #expect(Headless.isActive)
        #expect(RealDirectoryTrap.isTestProcess)
    }

    @Test func aFloatingPanelIsShownButNeverDrawn() {
        guard hasScreen else { return }
        let panel = FloatingPanel(size: NSSize(width: 240, height: 120))
        defer { panel.close() }
        panel.show()
        #expect(panel.alphaValue == 1)                    // the code sees what it set
        expectOrderedInButInvisible(panel)
    }

    @Test func aFadingFloatingPanelIsNeverDrawn() {
        guard hasScreen else { return }
        let panel = FloatingPanel(size: NSSize(width: 240, height: 120))
        panel.animatesFades = true
        defer { panel.close() }
        panel.show()
        expectOrderedInButInvisible(panel)
        panel.orderFront(nil)
        panel.alphaValue = 1
        expectOrderedInButInvisible(panel)
    }

    @Test func aNoticePanelIsNeverDrawn() {
        guard hasScreen else { return }
        let center = NoticeCenter(activities: ActivityCenter(scheduler: ManualScheduler()), islandIsListening: { false })
        let before = Set(NSApp.windows.map(\.windowNumber))
        center.show(Notice(id: "headless", title: "Copied", message: "Copied to the clipboard."))
        defer { center.dismiss(id: "headless") }
        // The notice's own panel (other suites may open windows meanwhile).
        let shown = NSApp.windows.filter {
            $0 is FloatingPanel && $0.isVisible && $0.frame.width == 360 && !before.contains($0.windowNumber)
        }
        #expect(!shown.isEmpty)
        shown.forEach { expectOrderedInButInvisible($0) }
    }

    /// Like the OCR overlay that once blacked out the screen: full screen, opaque black, above
    /// everything, made key.
    @Test func aFullScreenOpaqueOverlayIsNeverDrawn() throws {
        guard hasScreen, let screen = NSScreen.main else { return }
        let overlay = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        overlay.level = .screenSaver
        overlay.backgroundColor = .black
        overlay.isOpaque = true
        defer { overlay.orderOut(nil) }
        overlay.makeKeyAndOrderFront(nil)
        expectOrderedInButInvisible(overlay)
    }

    /// A plain window ordered in every other way, including a deferred one (its window-server
    /// window is made only when it is ordered in).
    @Test func everyWayOfOrderingInStaysInvisible() {
        guard hasScreen else { return }
        let deferred = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled],
                                backing: .buffered, defer: true)
        deferred.isReleasedWhenClosed = false
        defer { deferred.orderOut(nil) }
        deferred.orderFrontRegardless()
        expectOrderedInButInvisible(deferred)
        deferred.orderOut(nil)
        deferred.setIsVisible(true)
        expectOrderedInButInvisible(deferred)
        deferred.orderOut(nil)
        deferred.orderBack(nil)
        expectOrderedInButInvisible(deferred)
        deferred.alphaValue = 0.5
        #expect(deferred.alphaValue == 0.5)
        expectOrderedInButInvisible(deferred)
    }

    @Test func clickThroughIsKeptButTheCodeSeesItsOwnValue() {
        guard hasScreen else { return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        #expect(!window.ignoresMouseEvents)
        window.ignoresMouseEvents = true
        #expect(window.ignoresMouseEvents)
    }
}
