import AppKit
import Foundation
import Testing
@testable import QalmCore

/// Every qalm panel has a reliable way out and behaves like a native window (P1 panel exits).
@MainActor @Suite(.serialized) struct FloatingPanelExitTests {
    // MARK: Fakes

    @MainActor final class FakeApp: PanelFocusApp {
        var isTerminated = false
        var activations = 0
        func activate() { activations += 1 }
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
        var fakeOnActiveSpace = true
        var fakeOcclusionVisible = true
        override var isKeyWindow: Bool { fakeKey }
        override var isOnActiveSpace: Bool { fakeOnActiveSpace }
        override var occlusionState: NSWindow.OcclusionState { fakeOcclusionVisible ? .visible : [] }
    }

    final class EscapeHookPanel: FloatingPanel {
        var escapes = 0
        override func handleEscape() { escapes += 1 }
    }

    private func makePanel(_ make: () -> FloatingPanel = { FloatingPanel(size: NSSize(width: 200, height: 100)) })
        -> (FloatingPanel, () -> Int) {
        _ = NSApplication.shared
        let panel = make()
        // Other suites show and focus windows in parallel; a panel that loses key in the middle
        // of an Esc or ⌘W test must not close for that reason. Resign-key has its own test.
        panel.closesOnResignKey = false
        var closes = 0
        panel.onClose = { closes += 1 }
        quiet(panel)
        panel.orderFrontRegardless()
        return (panel, { closes })
    }

    private func key(_ keyCode: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: chars,
                                      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode))
    }

    /// Waits for the panel to close, however busy the main actor is (no fixed fade length).
    private func untilClosed(_ panel: NSWindow, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually(sourceLocation: sourceLocation) { !panel.isVisible }
    }

    /// For "nothing happened" checks on a panel that closes at once when not fading: lets queued
    /// main-actor work run. It cannot fail a correct panel; a longer wait would only make the check stricter.
    private func settle() async { await drainMainActor() }

    /// For a cancelled or reopened fade: the stale close fallback is a 0.08 s fade plus 60 ms
    /// away. There is nothing to observe when it does nothing, so wait past it. A late wake-up
    /// under load only makes the wait longer, which makes the check stricter, never flaky.
    private func outlastStaleFade() async {
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Test panels sit on the owner's screen only for as long as the test needs them: invisible
    /// and click-through.
    private func quiet(_ panel: NSPanel) {
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
    }

    // MARK: Esc, ⌘W, Close

    @Test func escClosesABasePanelWhateverHasFocus() async throws {
        let (panel, closes) = makePanel()
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func escClosesEvenWhileATextFieldHasFocusButNotWhileComposing() async throws {
        let (panel, closes) = makePanel()
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 120, height: 22))
        panel.contentView?.addSubview(field)
        #expect(panel.makeFirstResponder(field))
        let editor = try #require(panel.firstResponder as? NSTextView)   // the field editor has focus
        editor.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await settle()
        #expect(panel.isVisible)            // Esc cancels the composition first
        editor.unmarkText()
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func onEscapeGetsEscFirstAndCanLetThePanelClose() async throws {
        let (panel, closes) = makePanel()
        var handled = true
        var asked = 0
        panel.onEscape = { asked += 1; return handled }
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await settle()
        #expect(asked == 1)
        #expect(panel.isVisible)            // content went Back
        handled = false
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await untilClosed(panel)
        #expect(asked == 2)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func escIsLeftAloneWhenThePanelHandlesItItself() async throws {
        let (panel, closes) = makePanel()
        panel.closesOnEscape = false
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        await settle()
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()
    }

    @Test func aSubclassEscapeHookReplacesTheClose() async throws {
        let (panel, closes) = makePanel { EscapeHookPanel(size: NSSize(width: 200, height: 100)) }
        let hooked = try #require(panel as? EscapeHookPanel)
        panel.sendEvent(try key(53, "\u{1b}", window: panel))
        panel.cancelOperation(nil)
        await settle()
        #expect(hooked.escapes == 2)
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()
    }

    @Test func commandWClosesThroughKeyEquivalentAndSendEvent() async throws {
        let (a, closesA) = makePanel()
        #expect(a.performKeyEquivalent(with: try key(13, "w", .command, window: a)))
        await untilClosed(a)
        #expect(!a.isVisible && closesA() == 1)

        let (b, closesB) = makePanel()
        b.sendEvent(try key(13, "w", .command, window: b))
        await untilClosed(b)
        #expect(!b.isVisible && closesB() == 1)

        // ⌥⌘W and plain W are not Close.
        let (c, _) = makePanel()
        #expect(!c.performKeyEquivalent(with: try key(13, "w", [.command, .option], window: c)))
        #expect(!FloatingPanel.isCloseShortcut(try key(13, "w", window: c)))
        c.close()
    }

    @Test func performCloseClosesABorderlessPanelAndTheMenuItemIsEnabled() async throws {
        let (panel, closes) = makePanel()
        #expect(!panel.styleMask.contains(.closable))
        let item = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        #expect(panel.validateMenuItem(item))
        #expect(panel.validateUserInterfaceItem(item))
        panel.performClose(nil)
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
        #expect(!panel.validateMenuItem(item))   // nothing to close once hidden
    }

    @Test func anUnansweredCardIgnoresCommandWAndClose() async throws {
        let (panel, closes) = makePanel()
        panel.canDismissUnanswered = false
        let item = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        #expect(!panel.validateMenuItem(item))
        panel.performClose(nil)
        #expect(panel.performKeyEquivalent(with: try key(13, "w", .command, window: panel)))
        await settle()
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()                        // code can still close it
        #expect(!panel.isVisible)
    }

    @Test func dismissFadesThenClosesOnceAndCanBeCancelled() async {
        let (panel, closes) = makePanel()
        panel.animatesFades = true
        panel.dismiss()
        panel.dismiss()
        #expect(panel.isDismissing)
        #expect(panel.isVisible)            // still fading
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(!panel.isDismissing)
        #expect(closes() == 1)
        #expect(panel.alphaValue == 1)      // ready for the next show

        let (other, otherCloses) = makePanel()
        other.animatesFades = true
        other.dismiss()
        other.cancelDismiss()
        await outlastStaleFade()
        #expect(other.isVisible)
        #expect(other.alphaValue == 1)
        #expect(otherCloses() == 0)
        other.close()
    }

    @Test func aFadeStillEndsWhenTheMainActorIsBusyLongerThanTheFade() async {
        let (panel, closes) = makePanel()
        panel.animatesFades = true
        panel.dismiss()
        // A busy main actor (a loaded CI Mac) holds the fade's completion back past any fixed wait.
        let hog = Task { @MainActor in
            let end = ContinuousClock.now + .milliseconds(300)
            while ContinuousClock.now < end {}
        }
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
        await hog.value
    }

    @Test func reopeningDuringTheFadeKeepsThePanel() async {
        for reopen in [{ (p: FloatingPanel) in p.makeKeyAndOrderFront(nil) },
                       { (p: FloatingPanel) in p.orderFront(nil) },
                       { (p: FloatingPanel) in p.orderFrontRegardless() },
                       { (p: FloatingPanel) in p.orderFrontFading() }] {
            let (panel, closes) = makePanel()
            panel.animatesFades = true
            panel.dismiss()
            #expect(panel.isDismissing)
            reopen(panel)
            #expect(!panel.isDismissing)
            await outlastStaleFade()
            #expect(panel.isVisible)
            #expect(panel.alphaValue == 1)
            #expect(closes() == 0)
            panel.close()
        }
    }

    // MARK: Spaces

    @Test func persistentPanelsStayOnTheirSpaceTransientOnesJoinAll() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        #expect(panel.followsSpaces)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.transient))
        panel.closesOnResignKey = false
        #expect(!panel.followsSpaces)
        #expect(panel.collectionBehavior == [.moveToActiveSpace, .fullScreenAuxiliary])
        panel.closesOnResignKey = true
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .transient])
    }

    @Test func toastsAndQuietCardsCanFollowTheUserWhilePersistent() {
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        panel.followsSpaces = true
        panel.closesOnResignKey = false      // an explicit choice wins over the default
        #expect(panel.followsSpaces)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        panel.followsSpaces = false
        #expect(panel.collectionBehavior == [.moveToActiveSpace, .fullScreenAuxiliary])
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

    @Test func withoutARunningEventLoopDismissClosesAtOnce() {
        let (panel, closes) = makePanel()
        panel.animatesFades = false
        panel.dismiss()
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    @Test func onlyAPanelWhoseDisplayIsGoneIsStranded() {
        // Only 40 pt left on screen: too thin to grab, so it comes back.
        #expect(FloatingPanel.isStranded(NSRect(x: 1400, y: 100, width: 400, height: 300), visibleFrames: [main]))
        #expect(FloatingPanel.isStranded(NSRect(x: 5000, y: 3000, width: 400, height: 300), visibleFrames: [main]))
        // Pushed partly past the right edge: 140 pt still on screen, so it stays where the user put it.
        #expect(!FloatingPanel.isStranded(NSRect(x: 1300, y: 100, width: 400, height: 300), visibleFrames: [main]))
        #expect(!FloatingPanel.isStranded(NSRect(x: 2000, y: 100, width: 400, height: 300), visibleFrames: [main, side]))
        #expect(FloatingPanel.isStranded(NSRect(x: 2000, y: 100, width: 400, height: 300), visibleFrames: [main]))
    }

    @Test func aFrameAlreadyInsideIsUntouched() {
        let frame = NSRect(x: 100, y: 100, width: 400, height: 300)
        #expect(FloatingPanel.fitted(frame, visibleFrames: [main, side], fallback: side) == frame)
    }

    // MARK: Losing key

    @Test func resignKeyClosesTransientPanelsOnly() async {
        let (transient, closes) = makePanel()
        transient.closesOnResignKey = true
        transient.resignKey()
        await untilClosed(transient)
        #expect(!transient.isVisible)
        #expect(closes() == 1)

        let (persistent, persistentCloses) = makePanel()
        persistent.closesOnResignKey = false
        persistent.resignKey()
        await settle()
        #expect(persistent.isVisible)
        #expect(persistentCloses() == 0)
        persistent.close()
    }

    @Test func noResignObserverIsLeftOnAShownPanel() {
        _ = NSApplication.shared
        let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
        quiet(panel)
        panel.orderFrontRegardless()
        #expect(panel.closesOnResignKey)
        // The old per-panel block observer closed on this notification and was never removed;
        // now only a real `resignKey()` closes the panel.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        #expect(panel.isVisible)
        panel.close()
    }

    @Test func aReleasedPanelGoesAway() {
        weak var weakPanel: FloatingPanel?
        autoreleasepool {
            let panel = FloatingPanel(size: NSSize(width: 200, height: 100))
            weakPanel = panel
            panel.closesOnResignKey = false
            panel.onEscape = { false }
        }
        #expect(weakPanel == nil)   // the screen observer and the Esc hook hold no strong reference
    }

    @Test func nsPanelsOwnEscCloseIsNotUsedWhenThePanelHandlesEsc() {
        let (panel, closes) = makePanel()
        panel.closesOnEscape = false
        panel.cancelOperation(nil)          // NSPanel's version would performClose
        #expect(panel.isVisible)
        #expect(closes() == 0)
        panel.close()
    }

    // MARK: Toggle

    @Test func toggleClosesOnlyAPanelTheUserIsLookingAt() async throws {
        let action = FloatingPanel.toggleAction
        #expect(action(false, false, false, false) == .show)
        #expect(action(true, true, true, true) == .close)
        #expect(action(true, false, true, true) == .focus, "not key")
        #expect(action(true, true, false, true) == .focus, "on another Space")
        #expect(action(true, true, true, false) == .focus, "covered")

        let (raw, closes) = makePanel { KeyPanel(size: NSSize(width: 200, height: 100)) }
        let panel = try #require(raw as? KeyPanel)
        panel.fakeKey = true
        panel.fakeOnActiveSpace = false
        panel.toggle()
        await settle()
        #expect(panel.isVisible)            // on another Space: brought back, not closed
        panel.fakeOnActiveSpace = true
        panel.fakeKey = false
        panel.toggle()
        await settle()
        #expect(panel.isVisible)            // behind another window: brought back, not closed
        #expect(closes() == 0)
        panel.fakeKey = true
        panel.toggle()
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(closes() == 1)
    }

    // MARK: Focus

    private func focusPanel(host: FakeHost) -> KeyPanel {
        _ = NSApplication.shared
        let panel = KeyPanel(size: NSSize(width: 200, height: 100))
        panel.focusHost = host
        quiet(panel)
        panel.orderFrontRegardless()
        panel.becomeKey()
        return panel
    }

    @Test func closingAKeyPanelHandsFocusBackToThePreviousApp() async {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.dismiss()                     // Esc, ⌘W, Close or ✕
        await untilClosed(panel)
        #expect(!panel.isVisible)
        #expect(app.activations == 1)
        panel.close()                       // a second close does nothing more
        #expect(app.activations == 1)
    }

    @Test func closingFromCodeLeavesFocusToTheCaller() {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.close()                       // e.g. the switcher bringing another app forward
        #expect(app.activations == 0)
    }

    @Test func focusIsNotTakenBackAfterAClickElsewhere() async {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        panel.fakeKey = false               // another window already has the keys
        panel.dismiss()
        await untilClosed(panel)
        #expect(app.activations == 0)
    }

    @Test func focusStaysInQalmWhenAnotherQalmWindowIsOpen() async {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        host.otherVisible = true
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.dismiss()
        await untilClosed(panel)
        #expect(app.activations == 0)
    }

    @Test func nothingIsRememberedWhenQalmWasActive() async {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        host.isQalmActive = true
        let panel = focusPanel(host: host)
        panel.fakeKey = true
        panel.dismiss()
        await untilClosed(panel)
        #expect(app.activations == 0)
    }

    @Test func aQuitAppIsNotActivated() async {
        let host = FakeHost()
        let app = FakeApp()
        host.front = app
        let panel = focusPanel(host: host)
        app.isTerminated = true
        panel.fakeKey = true
        panel.dismiss()
        await untilClosed(panel)
        #expect(app.activations == 0)
    }

    @Test func theRealHostCountsOnlyWindowsThatKeepTheKeyboard() {
        _ = NSApplication.shared
        let closing = FloatingPanel(size: NSSize(width: 200, height: 100))
        let other = FloatingPanel(size: NSSize(width: 200, height: 100))
        let toast = FloatingPanel(size: NSSize(width: 200, height: 100))
        toast.becomesKeyOnlyIfNeeded = true
        [closing, toast, other].forEach { quiet($0) }
        closing.orderFrontRegardless()
        toast.orderFrontRegardless()
        #expect(!SystemPanelFocusHost.takesFocus(among: [closing, toast, other], excluding: closing),
                "a toast and a hidden panel do not keep focus in qalm")
        other.orderFrontRegardless()
        #expect(SystemPanelFocusHost.takesFocus(among: [closing, toast, other], excluding: closing))
        #expect(SystemPanelFocusHost().hasOtherVisibleWindow(excluding: closing))
        [closing, toast, other].forEach { $0.close() }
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
