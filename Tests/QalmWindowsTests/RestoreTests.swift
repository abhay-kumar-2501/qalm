import CoreGraphics
import Testing
@testable import QalmWindows

/// Spec 2.6: cycling only for the side halves, and the restore frame.
@MainActor @Suite struct RestoreTests {
    let original = rect(100, 100, 800, 600)

    func makeSnapper(_ provider: FakeWindowProvider, _ screens: [ScreenInfo] = Layouts.single) -> WindowSnapper {
        WindowSnapper(windows: provider, screens: FakeScreens(screens))
    }

    func makeSnapper(_ window: FakeWindow?) -> WindowSnapper {
        makeSnapper(FakeWindowProvider(window))
    }

    // MARK: Cycling

    @Test func onlySideHalvesCycle() {
        for action in SnapAction.allCases {
            #expect(action.cyclesSize == (action == .leftHalf || action == .rightHalf), "\(action)")
        }
    }

    @Test func leftThreeTimesThenHalfAgain() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        let widths = (0..<4).map { _ -> CGFloat in
            snapper.perform(.leftHalf)
            return window.current.width
        }
        #expect(widths == [735, 980, 490, 735])
    }

    @Test func rightHalfCyclesToo() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.rightHalf)
        snapper.perform(.rightHalf)
        #expect(window.current == rect(490, 37, 980, 849))
    }

    @Test func topAndBottomHalvesNeverCycle() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.topHalf)
        let top = window.current
        for _ in 0..<3 { snapper.perform(.topHalf) }
        #expect(window.current == top)
        #expect(top == rect(0, 37, 1470, 425))
        snapper.perform(.bottomHalf)
        let bottom = window.current
        for _ in 0..<3 { snapper.perform(.bottomHalf) }
        #expect(window.current == bottom)
        #expect(bottom == rect(0, 462, 1470, 424))
    }

    // MARK: Restore frame

    @Test func maximizeTwiceReturnsToOriginalWithinOnePoint() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        #expect(snapper.perform(.maximize) == .placed(frame: rect(0, 37, 1470, 849)))
        #expect(snapper.hasRestoreFrame(for: window))
        #expect(snapper.perform(.maximize) == .placed(frame: original))
        #expect(SnapGeometry.matches(window.current, original, tolerance: 1))
        #expect(!snapper.hasRestoreFrame(for: window))
        // The entry is cleared: a third press maximizes again, and a fourth restores again.
        #expect(snapper.perform(.maximize) == .placed(frame: rect(0, 37, 1470, 849)))
        #expect(snapper.perform(.maximize) == .placed(frame: original))
    }

    @Test func restoreFrameIsTheFrameBeforeTheFirstSnapOfASequence() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.leftHalf)
        snapper.perform(.leftHalf)
        snapper.perform(.topRight)
        snapper.perform(.maximize)
        #expect(snapper.restore() == .placed(frame: original))
        #expect(window.current == original)
    }

    @Test func windowMovedByHandStartsAFreshRestoreFrame() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.leftHalf)
        let byHand = rect(300, 200, 500, 400)
        window.current = byHand
        snapper.perform(.maximize)
        #expect(window.current == rect(0, 37, 1470, 849))
        snapper.perform(.maximize)
        #expect(window.current == byHand)           // not `original`
    }

    @Test func maximizedByHandWithoutRestoreFrameIsAFreshMaximize() {
        let window = FakeWindow(rect(0, 37, 1470, 849))
        let snapper = makeSnapper(window)
        #expect(snapper.perform(.maximize) == .placed(frame: rect(0, 37, 1470, 849)))
        #expect(!snapper.hasRestoreFrame(for: window))      // nothing sensible to go back to
        #expect(snapper.restore() == .refused(.noRestoreFrame))
    }

    @Test func resizedByHandAfterMaximizeIsNotRestored() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.maximize)
        window.current = rect(10, 50, 1000, 700)            // the user shrank it
        snapper.perform(.maximize)
        #expect(window.current == rect(0, 37, 1470, 849))   // fresh maximize, not a restore
        snapper.perform(.maximize)
        #expect(window.current == rect(10, 50, 1000, 700))
    }

    @Test func restoreWorksFromAnySnappedState() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        #expect(snapper.restore() == .refused(.noRestoreFrame))
        for action in SnapAction.allCases where action.displayOffset == nil {
            snapper.perform(action)
            #expect(snapper.restore() == .placed(frame: original), "\(action)")
            #expect(window.current == original)
        }
    }

    @Test func restoreAfterDisplayMoveGoesBackToTheOldDisplay() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        let snapper = WindowSnapper(windows: FakeWindowProvider(window), screens: FakeScreens(Layouts.sideBySide))
        snapper.perform(.nextDisplay)
        #expect(window.current.minX >= 1470)
        #expect(snapper.restore() == .placed(frame: rect(100, 100, 800, 600)))
        #expect(window.current == rect(100, 100, 800, 600))
    }

    @Test func restoreRefusals() {
        #expect(makeSnapper(nil).restore() == .refused(.noFocusedWindow))
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.maximize)
        window.isFullScreen = true
        #expect(snapper.restore() == .refused(.fullScreen))
        window.isFullScreen = false
        window.canSetPosition = false
        #expect(snapper.restore() == .refused(.notSettable))
        window.canSetPosition = true
        window.canSetSize = false
        #expect(snapper.restore() == .refused(.notSettable))
        window.canSetSize = true
        #expect(snapper.restore() == .placed(frame: original))
    }

    @Test func performCommandRestoreAndSnap() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        #expect(snapper.perform(.snap(.maximize)) == .placed(frame: rect(0, 37, 1470, 849)))
        #expect(snapper.perform(.restore) == .placed(frame: original))
        #expect(WindowCommand.restore.title == "Restore")
        #expect(WindowCommand.snap(.topLeft).title == "Top Left Quarter")
    }

    @Test func eachWindowHasItsOwnRestoreFrameAndCycle() {
        let a = FakeWindow(original)
        let b = FakeWindow(rect(400, 300, 300, 200))
        let provider = FakeWindowProvider(a)
        let snapper = makeSnapper(provider)
        snapper.perform(.maximize)
        provider.window = b
        snapper.perform(.leftHalf)
        provider.window = a
        // `a` still knows it was maximized by qalm: maximize again restores it.
        snapper.perform(.maximize)
        #expect(a.current == original)
        provider.window = b
        #expect(snapper.restore() == .placed(frame: rect(400, 300, 300, 200)))
    }

    @Test func windowThatStopsAnsweringIsForgotten() {
        let gone = FakeWindow(original)
        let live = FakeWindow(rect(10, 10, 300, 300))
        let provider = FakeWindowProvider(gone)
        let snapper = makeSnapper(provider)
        snapper.perform(.maximize)
        #expect(snapper.trackedWindowCount == 1)
        gone.answersFrame = false                   // the element became invalid
        provider.window = live
        snapper.perform(.maximize)
        #expect(snapper.trackedWindowCount == 1)    // `gone` was dropped, `live` added
        #expect(!snapper.hasRestoreFrame(for: gone))
    }

    @Test func leastRecentlyUsedWindowsAreEvictedPast32() {
        let provider = FakeWindowProvider(nil)
        let snapper = makeSnapper(provider)
        let windows = (0..<(WindowSnapper.capacity + 3)).map { FakeWindow(rect(CGFloat($0), 100, 400, 300)) }
        for window in windows {
            provider.window = window
            snapper.perform(.maximize)
        }
        #expect(snapper.trackedWindowCount == WindowSnapper.capacity)
        #expect(!snapper.hasRestoreFrame(for: windows[0]))
        #expect(!snapper.hasRestoreFrame(for: windows[2]))
        #expect(snapper.hasRestoreFrame(for: windows[3]))
        #expect(snapper.hasRestoreFrame(for: windows[windows.count - 1]))
    }

    @Test func usingAWindowRefreshesItsPlaceInTheLRU() {
        let provider = FakeWindowProvider(nil)
        let snapper = makeSnapper(provider)
        let first = FakeWindow(rect(0, 100, 400, 300))
        provider.window = first
        snapper.perform(.leftHalf)
        for i in 1..<WindowSnapper.capacity {
            provider.window = FakeWindow(rect(CGFloat(i), 100, 400, 300))
            snapper.perform(.leftHalf)
        }
        provider.window = first                      // touch it again before it is the oldest to go
        snapper.perform(.rightHalf)
        provider.window = FakeWindow(rect(500, 100, 400, 300))
        snapper.perform(.leftHalf)                   // one more than capacity
        #expect(snapper.hasRestoreFrame(for: first))
        #expect(snapper.trackedWindowCount == WindowSnapper.capacity)
    }

    @Test func resetForgetsEverything() {
        let window = FakeWindow(original)
        let snapper = makeSnapper(window)
        snapper.perform(.maximize)
        snapper.reset()
        #expect(snapper.restore() == .refused(.noRestoreFrame))
    }

    // MARK: Target app

    @Test func snapperUsesTheNamedAppsWindow() {
        let front = FakeWindow(rect(0, 0, 100, 100))
        let target = FakeWindow(original)
        let provider = FakeWindowProvider(front)
        provider.windowsByPID[4242] = target
        let snapper = makeSnapper(provider)
        #expect(snapper.perform(.snap(.maximize), pid: 4242) == .placed(frame: rect(0, 37, 1470, 849)))
        #expect(target.current == rect(0, 37, 1470, 849))
        #expect(front.calls.isEmpty)
        #expect(snapper.perform(.maximize, pid: 9999) == .refused(.noFocusedWindow))
    }

    @Test func providersWithoutPIDSupportFallBackToTheFrontWindow() {
        @MainActor final class FrontOnly: WindowProviding {
            let window: FakeWindow
            init(_ window: FakeWindow) { self.window = window }
            func focusedWindow() -> (any SnappableWindow)? { window }
        }
        let window = FakeWindow(original)
        let snapper = WindowSnapper(windows: FrontOnly(window), screens: FakeScreens(Layouts.single))
        #expect(snapper.perform(.maximize, pid: 77) == .placed(frame: rect(0, 37, 1470, 849)))
    }
}
