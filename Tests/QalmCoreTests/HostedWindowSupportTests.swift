import AppKit
import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct HostedWindowSupportTests {
    @MainActor private final class Counter: NSObject, NSWindowDelegate {
        var closes = 0
        func windowWillClose(_ notification: Notification) { closes += 1 }
    }

    @MainActor private final class ListeningView: NSView, EscapeConsuming {
        var isConsumingEscape = false
        override var acceptsFirstResponder: Bool { true }
    }

    private func makeWindow() -> (EscapeClosableWindow, Counter) {
        _ = NSApplication.shared
        let window = EscapeClosableWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let counter = Counter()
        window.delegate = counter
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        return (window, counter)
    }

    @Test func escClosesAPlainWindow() {
        let (window, counter) = makeWindow()
        #expect(window.canCloseOnEscape)
        window.cancelOperation(nil)
        #expect(counter.closes == 1)
    }

    @Test func escDoesNotCloseWhileAShortcutRecorderIsListening() {
        let (window, counter) = makeWindow()
        let view = ListeningView()
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view))
        view.isConsumingEscape = true
        window.cancelOperation(nil)
        #expect(counter.closes == 0 && !window.canCloseOnEscape)
        view.isConsumingEscape = false      // the recorder stopped listening
        window.cancelOperation(nil)
        #expect(counter.closes == 1)
    }

    @Test func escDoesNotCloseWhileATextFieldIsBeingEdited() {
        let (window, counter) = makeWindow()
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        editor.isFieldEditor = true
        window.contentView?.addSubview(editor)
        #expect(window.makeFirstResponder(editor))
        window.cancelOperation(nil)
        #expect(counter.closes == 0 && !window.canCloseOnEscape)
    }

    // MARK: Handing focus back

    @MainActor private final class World {
        var front: pid_t? = 100
        var running: Set<pid_t> = [100]
        var active = true
        var activated: [pid_t] = []
        var deactivations = 0
        lazy var focus = FocusReturn(
            ownPID: 1, frontmost: { [unowned self] in front }, isRunning: { [unowned self] in running.contains($0) },
            isActive: { [unowned self] in active }, activate: { [unowned self] in activated.append($0) },
            deactivate: { [unowned self] in deactivations += 1 })
    }

    @Test func closingTheLastWindowGivesFocusBackToThePreviousApp() {
        let w = World()
        w.focus.recordBeforeOpening()
        w.front = 1                               // qalm came forward
        w.focus.windowClosed(otherWindowOpen: false)
        #expect(w.activated == [100] && w.deactivations == 0)
    }

    @Test func closingWhileAnotherQalmWindowIsOpenChangesNothing() {
        let w = World()
        w.focus.recordBeforeOpening()
        w.focus.windowClosed(otherWindowOpen: true)
        #expect(w.activated.isEmpty && w.deactivations == 0)
        w.focus.windowClosed(otherWindowOpen: false)   // the last one: still remembers the app
        #expect(w.activated == [100])
    }

    @Test func qalmHidesWhenThePreviousAppIsGone() {
        let w = World()
        w.focus.recordBeforeOpening()
        w.running = []
        w.focus.windowClosed(otherWindowOpen: false)
        #expect(w.activated.isEmpty && w.deactivations == 1)
    }

    @Test func nothingHappensWhenTheUserAlreadySwitchedAway() {
        let w = World()
        w.focus.recordBeforeOpening()
        w.active = false
        w.focus.windowClosed(otherWindowOpen: false)
        #expect(w.activated.isEmpty && w.deactivations == 0)
    }

    @Test func focusReturnsToTheLastAppTheUserWasIn() {
        let w = World()
        w.running = [100, 200]
        w.focus.recordBeforeOpening()             // came from 100
        w.focus.noteActivated(200)                // then moved through app 200
        w.focus.noteActivated(1)                  // qalm itself is ignored
        w.focus.windowClosed(otherWindowOpen: false)
        #expect(w.activated == [200])
    }

    @Test func floatingPanelsCannotBeHiddenWithTheApp() {
        _ = NSApplication.shared
        #expect(FloatingPanel(size: NSSize(width: 100, height: 100)).canHide == false)
    }

    @Test func qalmItselfIsNeverTheAppToReturnTo() {
        let w = World()
        w.front = 1
        w.focus.recordBeforeOpening()
        w.focus.windowClosed(otherWindowOpen: false)
        #expect(w.activated.isEmpty && w.deactivations == 1)
    }
}
