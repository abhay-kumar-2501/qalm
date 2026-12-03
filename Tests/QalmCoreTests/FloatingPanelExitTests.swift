import AppKit
import Foundation
import Testing
@testable import QalmCore

/// Every qalm panel has a reliable way out and behaves like a native window (P1 panel exits).
@MainActor @Suite(.serialized) struct FloatingPanelExitTests {
    // MARK: Fakes

    final class FakeApp: PanelFocusApp {
        var isTerminated = false
        var activations = 0
        func activate() -> Bool {
            activations += 1
            return true
        }
    }

    @MainActor final class FakeHost: PanelFocusHost {
        var isQalmActive = false
        var front: FakeApp?
        var otherVisible = false
        func frontmostOtherApp() -> (any PanelFocusApp)? { front }
        func hasOtherVisibleWindow(excluding window: NSWindow) -> Bool { otherVisible }
    }

    /// A panel whose key status the test decides (a test process cannot reliably own the keys).
    final class KeyPanel: FloatingPanel {
        var fakeKey = false
        override var isKeyWindow: Bool { fakeKey }
    }

    final class EscapeHookPanel: FloatingPanel {
        var escapes = 0
        override func handleEscape() { escapes += 1 }
    }

    private func panel(_ make: () -> FloatingPanel = { FloatingPanel(size: NSSize(width: 200, height: 100)) })
        -> (FloatingPanel, () -> Int) {
        _ = NSApplication.shared
        let panel = make()
        var closes = 0
        panel.onClose = { closes += 1 }
        panel.orderFrontRegardless()
        return (panel, { closes })
    }

    private func key(_ keyCode: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: chars,
                                      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode))
    }

    /// Longer than the 0.08 s fade-out.
    private func afterFade() async {
        try? await Task.sleep(for: .milliseconds(300))
    }

    // MARK: Esc, ⌘W, Close

    @Test func escClosesABasePanelWhateverHasFocus() async throws {
        let (panel, closes) = panel()
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await afterFade()
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func escIsLeftAloneWhenThePanelHandlesItItself() async throws {
        let (panel, closes) = panel()
        panel.closesOnEscape = false
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await afterFade()
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()
    }

    @Test func aSubclassEscapeHookReplacesTheClose() async throws {
        let (panel, closes) = panel { EscapeHookPanel(size: NSSize(width: 200, height: 100)) }
        let hooked = try #require(panel as? EscapeHookPanel)
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        panel.cancelOperation(nil)
        await afterFade()
        #expect(hooked.escapes == 2)
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()
    }

    @Test func commandWClosesThroughKeyEquivalentAndSendEvent() async throws {
        let (a, closesA) = panel()
        #expect(a.performKeyEquivalent(with: try key(13, "w", .command, window: a)))
        await afterFade()
        #expect(!a.isVisible && closesA() == 1)

        let (b, closesB) = panel()
        b.sendEvent(try key(13, "w", .command, window: b))
        await afterFade()
        #expect(!b.isVisible && closesB() == 1)

        // ⌥⌘W and plain W are not Close.
        let (c, _) = panel()
        #expect(!c.performKeyEquivalent(with: try key(13, "w", [.command, .option], window: c)))
        #expect(!FloatingPanel.isCloseShortcut(try key(13, "w", window: c)))
        c.close()
    }

    @Test func performCloseClosesABorderlessPanelAndTheMenuItemIsEnabled() async throws {
        let (panel, closes) = panel()
        #expect(!panel.styleMask.contains(.closable))
        let item = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        #expect(panel.validateUserInterfaceItem(item))
        panel.performClose(nil)
        await afterFade()
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func dismissFadesThenClosesOnceAndCanBeCancelled() async {
        let (panel, closes) = panel()
        panel.dismiss()
        panel.dismiss()
        #expect(panel.isDismissing)
        #expect(panel.isVisible)            // still fading
        await afterFade()
        #expect(!panel.isVisible)
        #expect(!panel.isDismissing)
        #expect(closes() == 1)
        #expect(panel.alphaValue == 1)      // ready for the next show

        let (other, otherCloses) = panel()
        other.dismiss()
        other.cancelDismiss()
        await afterFade()
        #expect(other.isVisible)
        #expect(other.alphaValue == 1)
        #expect(otherCloses() == 0)
        other.close()
    }

    // MARK: Spaces

    @Test func persistentPanelsStayOnTheirSpaceTransientOnesJoinAll() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.transient))
        panel.closesOnResignKey = false
        #expect(panel.collectionBehavior == [.moveToActiveSpace, .fullScreenAuxiliary])
        #expect(!panel.collectionBehavior.contains(.canJoinAllSpaces))
        panel.closesOnResignKey = true
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .transient])
    }

    // MARK: Placement

    private let main = NSRect(x: 0, y: 0, width: 1440, height: 875)
    private let side = NSRect(x: 1440, y: 0, width: 1920, height: 1055)

    @Test func anOffScreenFrameComesBackToTheMouseScreen() {
        let gone = NSRect(x: 5000, y: 3000, width: 400, height: 300)   // display unplugged
        let out = FloatingPanel.fitted(gone, visibleFrames: [main, side], fallback: main)
        #expect(main.contains(out))
        #expect(out.size == gone.size)
    }

    @Test func aMostlyOffScreenFrameUsesTheMouseScreen() {
        // 30 % on the side display: less than half visible, so it moves to the mouse's screen.
        let frame = NSRect(x: 3360 - 120, y: 100, width: 400, height: 300)
        let out = FloatingPanel.fitted(frame, visibleFrames: [main, side], fallback: main)
        #expect(main.contains(out))
    }

    @Test func aMostlyVisibleFrameStaysOnItsScreenAndIsNudgedIn() {
        let frame = NSRect(x: 3360 - 300, y: 100, width: 400, height: 300)   // 75 % on the side display
        let out = FloatingPanel.fitted(frame, visibleFrames: [main, side], fallback: main)
        #expect(side.contains(out))
        #expect(out.maxX == side.maxX)
        #expect(out.size == frame.size)
    }

    @Test func anOversizedFrameIsShrunkToTheVisibleFrame() {
        let frame = NSRect(x: 100, y: 0, width: 2000, height: 1200)
        let out = FloatingPanel.fitted(frame, visibleFrames: [main], fallback: main)
        #expect(out == main)
        let near = FloatingPanel.fit(NSRect(x: 1300, y: -50, width: 300, height: 200), in: main)
        #expect(main.contains(near))
        #expect(near.size == NSSize(width: 300, height: 200))
    }

    @Test func aFrameAlreadyInsideIsUntouched() {
        let frame = NSRect(x: 100, y: 100, width: 400, height: 300)
        #expect(FloatingPanel.fitted(frame, visibleFrames: [main, side], fallback: side) == frame)
    }

    // MARK: Losing key

    @Test func resignKeyClosesTransientPanelsOnly() async {
        let (transient, closes) = panel()
        transient.resignKey()
        await afterFade()
        #expect(!transient.isVisible)
        #expect(closes() == 1)

        let (persistent, persistentCloses) = panel()
        persistent.closesOnResignKey = false
        persistent.resignKey()
        await afterFade()
        #expect(persistent.isVisible)
        #expect(persistentCloses() == 0)
        persistent.close()
    }

    @Test func aReleasedPanelGoesAway() {
        weak var weakPanel: FloatingPanel?
        autoreleasepool {
            let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
            weakPanel = panel
            panel.closesOnResignKey = true
        }
        #expect(weakPanel == nil)
    }

    // MARK: Toggle

    @Test func toggleClosesOnlyAKeyPanel() {
        #expect(FloatingPanel.toggleAction(isVisible: false, isKey: false) == .show)
        #expect(FloatingPanel.toggleAction(isVisible: true, isKey: false) == .focus)
        #expect(FloatingPanel.toggleAction(isVisible: true, isKey: true) == .close)

        let (raw, closes) = panel { KeyPanel(size: NSSize(width: 200, height: 100)) }
        let panel = raw as! KeyPanel
        panel.fakeKey = false
        panel.toggle()
        #expect(panel.isVisible)            // behind another window: brought back, not closed
        #expect(closes() == 0)
        panel.fakeKey = true
        panel.toggle()
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    // MARK: Focus

    private func focusPanel(host: FakeHost) -> KeyPanel {
        _ = NSApplication.shared
        let panel = KeyPanel(size: NSSize(width: 200, height: 100))
        panel.focusHost = host
        panel.orderFrontRegardless()
        panel.becomeKey()
        return panel
    }

    @Test func closingAKeyPanelHandsFocusBackToThePreviousApp() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.close()
        #expect(app.activations == 1)
        panel.close()                       // a second close does nothing more
        #expect(app.activations == 1)
    }

    @Test func focusIsNotTakenBackAfterAClickElsewhere() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        panel.fakeKey = false               // another window already has the keys
        panel.close()
        #expect(app.activations == 0)
    }

    @Test func focusStaysInQalmWhenAnotherQalmWindowIsOpen() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        host.otherVisible = true
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.close()
        #expect(app.activations == 0)
    }

    @Test func nothingIsRememberedWhenQalmWasActive() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        host.isQalmActive = true
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.close()
        #expect(app.activations == 0)
    }

    @Test func aQuitAppIsNotActivated() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        app.isTerminated = true
        panel.fakeKey = true
        panel.close()
        #expect(app.activations == 0)
    }

    // MARK: Title

    @Test func theTitleIsAnnouncedAndShownOnlyOnTitledPanels() {
        let borderless = FloatingPanel(size: NSSize(width: 200, height: 100), title: "Shortcuts")
        #expect(borderless.title == "Shortcuts")
        #expect(borderless.accessibilityTitle() == "Shortcuts")
        #expect(borderless.titleVisibility == .hidden)

        let titled = FloatingPanel(size: NSSize(width: 200, height: 100), titled: true, title: "Downloads")
        #expect(titled.titleVisibility == .visible)
        titled.title = "Recent"
        #expect(titled.accessibilityTitle() == "Recent")

        let untitled = FloatingPanel(size: NSSize(width: 200, height: 100), titled: true)
        #expect(untitled.titleVisibility == .hidden)
    }
}
