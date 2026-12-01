import CoreGraphics
import Testing
@testable import AvionicsWindows

@Suite struct SwitcherOrderingTests {
    func ax(_ pid: pid_t, _ title: String, _ frame: CGRect?, minimized: Bool = false) -> AXWindowRecord {
        AXWindowRecord(pid: pid, appName: "App\(pid)", title: title, frame: frame, isMinimized: minimized)
    }

    @Test func twoWindowsOfOneAppAreTwoRowsInZOrder() {
        let axWindows = [ax(1, "Doc A", rect(0, 0, 500, 400)), ax(1, "Doc B", rect(600, 0, 500, 400)),
                         ax(2, "Mail", rect(100, 100, 800, 600))]
        let onScreen = [OnScreenWindow(pid: 1, frame: rect(600, 0, 500, 400)),
                        OnScreenWindow(pid: 2, frame: rect(100, 100, 800, 600)),
                        OnScreenWindow(pid: 1, frame: rect(0, 0, 500, 400))]
        let result = SwitcherOrdering.order(onScreen: onScreen, axWindows: axWindows, appOrder: [1, 2])
        #expect(result.indices == [1, 2, 0])
        #expect(result.onScreenCount == 3)
    }

    @Test func offScreenAndMinimizedFollowGroupedByApp() {
        let axWindows = [
            ax(1, "A1", rect(0, 0, 500, 400)),
            ax(2, "B min", rect(0, 0, 500, 400), minimized: true),
            ax(1, "A other Space", rect(10, 10, 300, 300)),
            ax(3, "C hidden", rect(0, 0, 200, 200)),
            ax(2, "B1", rect(700, 0, 400, 400)),
        ]
        let onScreen = [OnScreenWindow(pid: 2, frame: rect(700, 0, 400, 400)),
                        OnScreenWindow(pid: 1, frame: rect(0, 0, 500, 400))]
        let result = SwitcherOrdering.order(onScreen: onScreen, axWindows: axWindows, appOrder: [3, 1, 2])
        // On screen: B1, A1. Then app groups in on-screen order (2, 1), then the rest (3).
        #expect(result.indices == [4, 0, 1, 2, 3])
        #expect(result.onScreenCount == 2)
    }

    @Test func minimizedWindowNeverMatchesOnScreenFrame() {
        let axWindows = [ax(1, "min", rect(0, 0, 500, 400), minimized: true), ax(1, "vis", rect(0, 0, 500, 400))]
        let result = SwitcherOrdering.order(onScreen: [OnScreenWindow(pid: 1, frame: rect(0, 0, 500, 400))],
                                            axWindows: axWindows, appOrder: [1])
        #expect(result.indices == [1, 0])
    }

    @Test func identicalFramesMatchOnceEach() {
        let axWindows = [ax(1, "Tab 1", rect(0, 0, 500, 400)), ax(1, "Tab 2", rect(0, 0, 500, 400))]
        let onScreen = Array(repeating: OnScreenWindow(pid: 1, frame: rect(0, 0, 500, 400)), count: 2)
        let result = SwitcherOrdering.order(onScreen: onScreen, axWindows: axWindows, appOrder: [1])
        #expect(result.indices == [0, 1])
        #expect(result.onScreenCount == 2)
    }

    @Test func unmatchedCGWindowsAreDroppedAndPIDMustMatch() {
        let axWindows = [ax(1, "A", rect(0, 0, 500, 400))]
        let onScreen = [OnScreenWindow(pid: 9, frame: rect(0, 0, 500, 400)),     // other process, same frame
                        OnScreenWindow(pid: 1, frame: rect(1, 1, 501, 399))]     // within 2 pt
        let result = SwitcherOrdering.order(onScreen: onScreen, axWindows: axWindows, appOrder: [])
        #expect(result.indices == [0])
        #expect(result.onScreenCount == 1)
    }

    @Test func windowWithoutFrameStillListed() {
        let result = SwitcherOrdering.order(onScreen: [], axWindows: [ax(4, "?", nil)], appOrder: [])
        #expect(result.indices == [0])
        #expect(result.onScreenCount == 0)
    }
}

func rows(_ titles: [String]) -> [SwitcherRow] {
    titles.enumerated().map {
        SwitcherRow(id: $0.offset, pid: pid_t($0.offset), title: $0.element, appName: "App \($0.element)",
                    isMinimized: false, isOnScreen: true)
    }
}

@Suite struct SwitcherSessionTests {
    @Test func firstForwardPressSelectsSecondRow() {
        #expect(SwitcherSession(rows: rows(["a", "b", "c"]), forward: true).selected?.title == "b")
        #expect(SwitcherSession(rows: rows(["a"]), forward: true).selected?.title == "a")
        #expect(SwitcherSession(rows: rows(["a", "b", "c"]), forward: false).selected?.title == "c")
        #expect(SwitcherSession(rows: [], forward: true).selected == nil)
    }

    @Test func moveWraps() {
        var s = SwitcherSession(rows: rows(["a", "b", "c"]), forward: true)
        s.move(by: 1); #expect(s.selected?.title == "c")
        s.move(by: 1); #expect(s.selected?.title == "a")
        s.move(by: -1); #expect(s.selected?.title == "c")
    }

    @Test func filterMatchesTitleOrAppNameAndResetsSelection() {
        var s = SwitcherSession(rows: [
            SwitcherRow(id: 0, pid: 1, title: "Inbox", appName: "Mail", isMinimized: false, isOnScreen: true),
            SwitcherRow(id: 1, pid: 2, title: "README.md", appName: "TextEdit", isMinimized: false, isOnScreen: true),
            SwitcherRow(id: 2, pid: 3, title: "notes", appName: "Notes", isMinimized: false, isOnScreen: true),
        ], forward: true)
        s.setFilter("txed")
        #expect(s.visible.map(\.id) == [1])
        #expect(s.selected?.id == 1)
        s.setFilter("note")
        #expect(s.visible.map(\.id) == [2])
        s.setFilter("zzz")
        #expect(s.visible.isEmpty && s.selected == nil)
        s.move(by: 1)                                   // no crash on empty
        s.setFilter("")
        #expect(s.visible.count == 3 && s.selectedIndex == 0)
    }

    @Test func selectByID() {
        var s = SwitcherSession(rows: rows(["a", "b", "c"]), forward: true)
        s.select(id: 2)
        #expect(s.selected?.title == "c")
        s.select(id: 99)
        #expect(s.selected?.title == "c")
    }
}

@MainActor @Suite struct WindowSwitcherTests {
    let windows = [FakeSwitchable("front"), FakeSwitchable("previous"), FakeSwitchable("third")]
    let presenter = FakePresenter()

    func makeSwitcher(held: Bool = true, entries: Int? = nil) -> (WindowSwitcher, FakeModifiers) {
        let count = entries ?? windows.count
        let all = rows(["front", "previous", "third"])
        let enumerator = FakeEnumerator((0..<count).map { (all[$0], windows[$0] as any SwitchableWindow) })
        let modifiers = FakeModifiers(held: held)
        return (WindowSwitcher(enumerator: enumerator, presenter: presenter, modifiers: modifiers), modifiers)
    }

    @Test func quickTapAndReleaseSwitchesToPreviousWindow() {
        let (switcher, _) = makeSwitcher()
        #expect(switcher.hotkeyPressed(forward: true))
        #expect(presenter.showCount == 1 && switcher.isOpen)
        presenter.callbacks?.modifiersChanged(false)
        #expect(windows[1].focusCount == 1)
        #expect(!switcher.isOpen && presenter.hideCount == 1)
        #expect(windows[0].focusCount == 0 && windows[2].focusCount == 0)
    }

    @Test func holdingAndTappingWalksTheList() {
        let (switcher, _) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)          // previous
        switcher.hotkeyPressed(forward: true)          // third
        #expect(switcher.model.session?.selected?.title == "third")
        switcher.hotkeyPressed(forward: true)          // wraps to front
        #expect(switcher.model.session?.selected?.title == "front")
        switcher.hotkeyPressed(forward: false)         // back to third
        #expect(presenter.showCount == 1)
        presenter.callbacks?.modifiersChanged(true)     // e.g. Shift released: still held
        #expect(switcher.isOpen)
        presenter.callbacks?.modifiersChanged(false)
        #expect(windows[2].focusCount == 1)
    }

    @Test func escapeCancelsWithFocusUnchanged() {
        let (switcher, _) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        #expect(presenter.callbacks?.key(.cancel) == true)
        #expect(!switcher.isOpen)
        #expect(windows.allSatisfy { $0.focusCount == 0 })
        // A late modifier release after cancelling does nothing.
        switcher.modifiersChanged(held: false)
        #expect(windows.allSatisfy { $0.focusCount == 0 })
    }

    @Test func modifiersAlreadyUpKeepsPanelOpenUntilReturn() {
        let (switcher, _) = makeSwitcher(held: false)
        switcher.hotkeyPressed(forward: true)
        presenter.callbacks?.modifiersChanged(false)
        #expect(switcher.isOpen)
        #expect(switcher.handle(.down))
        #expect(switcher.handle(.up))
        #expect(switcher.handle(.tab(backward: false)))
        #expect(switcher.handle(.commit))
        #expect(windows[2].focusCount == 1)
        #expect(!switcher.isOpen)
    }

    @Test func clickCommitsClickedRow() {
        let (switcher, _) = makeSwitcher(held: false)
        switcher.hotkeyPressed(forward: true)
        presenter.callbacks?.clicked(0)
        #expect(windows[0].focusCount == 1)
        #expect(!switcher.isOpen)
    }

    @Test func typingFiltersThenCommits() {
        let (switcher, _) = makeSwitcher(held: false)
        switcher.hotkeyPressed(forward: true)
        #expect(switcher.handle(.text("th")))
        #expect(switcher.model.session?.visible.map(\.title) == ["third"])
        #expect(switcher.handle(.deleteBackward))
        #expect(switcher.model.session?.filter == "t")
        _ = switcher.handle(.text("h"))
        _ = switcher.handle(.commit)
        #expect(windows[2].focusCount == 1)
    }

    @Test func commitWithNoMatchFocusesNothing() {
        let (switcher, _) = makeSwitcher(held: false)
        switcher.hotkeyPressed(forward: true)
        _ = switcher.handle(.text("zzzz"))
        _ = switcher.handle(.commit)
        #expect(windows.allSatisfy { $0.focusCount == 0 })
        #expect(!switcher.isOpen)
    }

    @Test func panelLosingKeyCancels() {
        let (switcher, _) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        presenter.callbacks?.closed()
        #expect(!switcher.isOpen)
        #expect(windows.allSatisfy { $0.focusCount == 0 })
    }

    @Test func noWindowsReportsFailure() {
        let (switcher, _) = makeSwitcher(entries: 0)
        #expect(!switcher.hotkeyPressed(forward: true))
        #expect(presenter.showCount == 0 && !switcher.isOpen)
    }

    @Test func keysIgnoredWhenClosed() {
        let (switcher, _) = makeSwitcher()
        #expect(!switcher.handle(.commit))
        switcher.cancel()
        #expect(presenter.hideCount == 0)
    }
}
