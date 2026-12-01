import CoreGraphics
import Testing
@testable import QalmWindows

@MainActor @Suite struct SnapperTests {
    func makeSnapper(_ window: FakeWindow?, _ screens: [ScreenInfo] = Layouts.single) -> WindowSnapper {
        WindowSnapper(windows: FakeWindowProvider(window), screens: FakeScreens(screens))
    }

    @Test func placesWindowExactlyAndSetsPositionSizePosition() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        let outcome = makeSnapper(window).perform(.leftHalf)
        #expect(outcome == .placed(frame: rect(0, 37, 735, 849)))
        #expect(window.current == rect(0, 37, 735, 849))
        #expect(window.calls == [.position(CGPoint(x: 0, y: 37)), .size(CGSize(width: 735, height: 849)),
                                 .position(CGPoint(x: 0, y: 37))])
        #expect(window.frameChangeGroups == 1)
    }

    @Test(arguments: SnapAction.allCases.filter { $0.displayOffset == nil })
    func everyActionLandsOnComputedFrameOnEachLayout(action: SnapAction) {
        for (name, screens) in Layouts.all {
            for screen in ScreenGeometry.axScreens(screens) {
                let start = rect(screen.visibleFrame.minX + 50, screen.visibleFrame.minY + 50, 700, 500)
                let window = FakeWindow(start)
                let expected = SnapGeometry.frame(for: action, window: start, visible: screen.visibleFrame)
                let outcome = makeSnapper(window, screens).perform(action)
                #expect(outcome == .placed(frame: expected), "\(name) \(action)")
                #expect(SnapGeometry.matches(window.current, expected), "\(name) \(action)")
            }
        }
    }

    @Test func refusesNativeFullScreenWithoutTouchingIt() {
        let window = FakeWindow(rect(0, 0, 1470, 956))
        window.isFullScreen = true
        let snapper = makeSnapper(window)
        for action in SnapAction.allCases {
            #expect(snapper.perform(action) == .refused(.fullScreen))
        }
        #expect(window.calls.isEmpty)
        #expect(window.current == rect(0, 0, 1470, 956))
    }

    @Test func refusesWithoutFocusedWindow() {
        #expect(makeSnapper(nil).perform(.maximize) == .refused(.noFocusedWindow))
        let silent = FakeWindow(rect(0, 0, 100, 100))
        silent.answersFrame = false
        #expect(makeSnapper(silent).perform(.maximize) == .refused(.noFocusedWindow))
    }

    @Test func refusesWhenPositionNotSettable() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        window.canSetPosition = false
        #expect(makeSnapper(window).perform(.center) == .refused(.notSettable))
        #expect(window.calls.isEmpty)
    }

    @Test func nonResizableWindowRefusesResizeButCanBeCentred() {
        let window = FakeWindow(rect(100, 100, 400, 300))
        window.canSetSize = false
        let snapper = makeSnapper(window)
        #expect(snapper.perform(.leftHalf) == .refused(.notSettable))
        #expect(snapper.perform(.maximize) == .refused(.notSettable))
        #expect(window.calls.isEmpty)
        #expect(snapper.perform(.center) == .placed(frame: rect(535, 312, 400, 300)))
        #expect(window.calls.allSatisfy { if case .size = $0 { return false } else { return true } })
    }

    @Test func minimumSizeStaysAnchoredToSnappedEdge() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        window.minSize = CGSize(width: 900, height: 0)
        let outcome = makeSnapper(window).perform(.rightHalf)
        #expect(outcome == .placed(frame: rect(570, 37, 900, 849)))
        #expect(window.current.maxX == 1470)
    }

    @Test func terminalCellSizingStaysOnEdgesWithoutOverflow() {
        let snapperWindow = FakeWindow(rect(100, 100, 800, 600))
        snapperWindow.cell = CGSize(width: 9, height: 14)
        let snapper = makeSnapper(snapperWindow)
        let v = rect(0, 37, 1470, 849)

        #expect(snapper.perform(.rightHalf) == .placed(frame: rect(741, 37, 729, 840)))
        #expect(snapper.perform(.bottomRight) == .placed(frame: rect(741, 466, 729, 420)))
        #expect(snapper.perform(.bottomHalf) == .placed(frame: rect(0, 466, 1467, 420)))
        #expect(snapper.perform(.lastThird) == .placed(frame: rect(984, 37, 486, 840)))
        for action in SnapAction.allCases where action.displayOffset == nil {
            #expect(snapper.perform(action) != .refused(.notSettable))
            #expect(v.contains(snapperWindow.current), "\(action) overflowed: \(snapperWindow.current)")
        }
    }

    @Test func repeatedHalfKeyCyclesWidth() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        let snapper = makeSnapper(window)
        let widths = (0..<4).map { _ -> CGFloat in
            snapper.perform(.leftHalf)
            return window.current.width
        }
        #expect(widths == [735, 980, 490, 735])
        // A different half key starts over at 1/2.
        snapper.perform(.rightHalf)
        #expect(window.current == rect(735, 37, 735, 849))
    }

    @Test func cycleRestartsAfterUserMovesWindow() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        let snapper = makeSnapper(window)
        snapper.perform(.leftHalf)
        window.current = rect(300, 200, 735, 849)       // the user dragged it
        snapper.perform(.leftHalf)
        #expect(window.current.width == 735)
    }

    @Test func cycleIsPerWindow() {
        let a = FakeWindow(rect(100, 100, 800, 600))
        let provider = FakeWindowProvider(a)
        let snapper = WindowSnapper(windows: provider, screens: FakeScreens(Layouts.single))
        snapper.perform(.leftHalf)
        let b = FakeWindow(rect(0, 37, 735, 849))       // already sits on the left half
        provider.window = b
        snapper.perform(.leftHalf)
        #expect(b.current.width == 735)
    }

    @Test func cycleWithTerminalSizing() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        window.cell = CGSize(width: 9, height: 14)
        let snapper = makeSnapper(window)
        snapper.perform(.leftHalf)
        snapper.perform(.leftHalf)
        #expect(window.current.width == 972)            // 2/3 of 1470 = 980, down to whole cells
    }

    @Test func nextDisplayKeepsProportions() {
        let window = FakeWindow(rect(0, 37, 735, 849))
        let snapper = makeSnapper(window, Layouts.sideBySide)
        #expect(snapper.perform(.nextDisplay) == .placed(frame: rect(1470, -260, 1280, 1416)))
        #expect(snapper.perform(.nextDisplay) == .placed(frame: rect(0, 37, 735, 849)))      // wraps back
        #expect(snapper.perform(.previousDisplay) == .placed(frame: rect(1470, -260, 1280, 1416)))
    }

    @Test func nextDisplayAcrossStackedLayout() {
        let window = FakeWindow(rect(796, 38, 716, 944))           // right half of the built-in
        let snapper = makeSnapper(window, Layouts.stacked)
        #expect(snapper.perform(.previousDisplay) == .placed(frame: rect(756, -1056, 960, 1056)))
    }

    @Test func nextDisplayWithOneDisplayRefuses() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        #expect(makeSnapper(window).perform(.nextDisplay) == .refused(.singleDisplay))
        #expect(makeSnapper(window).perform(.previousDisplay) == .refused(.singleDisplay))
        #expect(window.calls.isEmpty)
    }

    @Test func nonResizableWindowMovesDisplayKeepingSize() {
        let window = FakeWindow(rect(100, 100, 400, 300))
        window.canSetSize = false
        let snapper = makeSnapper(window, Layouts.sideBySide)
        guard case .placed(let r, _) = snapper.perform(.nextDisplay) else {
            Issue.record("expected a move")
            return
        }
        #expect(r.size == CGSize(width: 400, height: 300))
        #expect(ScreenGeometry.axScreens(Layouts.sideBySide)[1].visibleFrame.contains(r))
    }

    @Test func noScreensRefuses() {
        let window = FakeWindow(rect(100, 100, 800, 600))
        #expect(makeSnapper(window, []).perform(.maximize) == .refused(.noScreen))
    }
}
