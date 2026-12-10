import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@Suite struct SwitcherSectionTests {
    func row(_ id: Int, pid: pid_t, onScreen: Bool, minimized: Bool = false) -> SwitcherRow {
        SwitcherRow(id: id, pid: pid, title: "W\(id)", appName: "App\(pid)", isMinimized: minimized, isOnScreen: onScreen)
    }

    @Test func thisSpaceThenOtherWindowsGroupedByApp() {
        let rows = [row(0, pid: 1, onScreen: true), row(1, pid: 2, onScreen: false), row(2, pid: 3, onScreen: true),
                    row(3, pid: 4, onScreen: false), row(4, pid: 2, onScreen: false, minimized: true)]
        let sections = SwitcherSections.sections(rows)
        #expect(sections.map(\.title) == ["This Space", "Other windows"])
        #expect(sections[0].rows.map(\.id) == [0, 2])
        #expect(sections[1].rows.map(\.id) == [1, 4, 3])              // app 2's windows together
        #expect(SwitcherSections.displayOrder(rows).map(\.id) == [0, 2, 1, 4, 3])
        #expect(SwitcherSections.sections(rows.filter(\.isOnScreen)).map(\.title) == ["This Space"])
        #expect(SwitcherSections.sections([]).isEmpty)
    }

    @Test func badgesHaveAccessibilityLabels() {
        #expect(SwitcherSections.badgeLabels(row(0, pid: 1, onScreen: false, minimized: true), displayName: nil) == ["Minimized"])
        #expect(SwitcherSections.badgeLabels(row(0, pid: 1, onScreen: false), displayName: "LG UltraFine")
                == ["On another Space", "On LG UltraFine"])
        var hidden = row(0, pid: 1, onScreen: false)
        hidden.isAppHidden = true
        #expect(SwitcherSections.badgeLabels(hidden, displayName: nil) == ["Hidden"])
        #expect(SwitcherSections.badgeLabels(row(0, pid: 1, onScreen: true), displayName: nil).isEmpty)
        #expect(SwitcherSections.countText(9) == "9 windows")
        #expect(SwitcherSections.countText(1) == "1 window")
    }

    @Test func rowGainsDefaultedFields() {
        let plain = SwitcherRow(id: 0, pid: 1, title: "t", appName: "a", isMinimized: false, isOnScreen: true)
        #expect(plain.frame == nil && plain.screenIndex == nil && plain.windowNumber == nil && plain.bundlePath == nil)
    }

    @Test func orderingReportsTheMatchedWindowNumbers() {
        let ax = [AXWindowRecord(pid: 1, appName: "A", title: "a", frame: rect(0, 0, 500, 400), isMinimized: false),
                  AXWindowRecord(pid: 1, appName: "A", title: "b", frame: rect(600, 0, 500, 400), isMinimized: false)]
        let cg = [OnScreenWindow(pid: 1, frame: rect(600, 0, 500, 400), windowNumber: 77)]
        let result = SwitcherOrdering.orderMatching(onScreen: cg, axWindows: ax, appOrder: [1])
        #expect(result.indices == [1, 0])
        #expect(result.onScreenCount == 1)
        #expect(result.matches == [1: 0])
    }

    @Test func gridMovesInTwoDimensions() {
        // 10 tiles, 4 columns: rows 0-3, 4-7, 8-9.
        #expect(SwitcherGrid.move(from: 1, dx: 1, dy: 0, count: 10) == 2)
        #expect(SwitcherGrid.move(from: 9, dx: 1, dy: 0, count: 10) == 0)          // wraps
        #expect(SwitcherGrid.move(from: 0, dx: -1, dy: 0, count: 10) == 9)
        #expect(SwitcherGrid.move(from: 1, dx: 0, dy: 1, count: 10) == 5)
        #expect(SwitcherGrid.move(from: 5, dx: 0, dy: 1, count: 10) == 9)
        #expect(SwitcherGrid.move(from: 6, dx: 0, dy: 1, count: 10) == 6)          // nothing below: stays
        #expect(SwitcherGrid.move(from: 2, dx: 0, dy: -1, count: 10) == 2)
        #expect(SwitcherGrid.move(from: 0, dx: 0, dy: 1, count: 0) == 0)
        #expect(SwitcherGrid.tileSize == CGSize(width: 216, height: 150))
    }

    @MainActor @Test func thumbnailLoadSkipsCaptureWithoutScreenRecording() {
        var checks = 0
        let thumbnails = WindowThumbnails(preflight: { checks += 1; return false })
        thumbnails.load([1, 2, 3])
        #expect(checks == 1)
        #expect(!thumbnails.isCapturing)
        #expect(thumbnails.store.images.isEmpty)
        thumbnails.load([1, 2, 3])          // not remembered as requested: asks again
        #expect(checks == 2 && !thumbnails.isCapturing)
    }

    @Test func thumbnailQueueAndSize() {
        #expect(WindowThumbnails.queue([3, 1, 3, 2, 1], skipping: [2]) == [3, 1])
        #expect(WindowThumbnails.height(for: rect(0, 0, 1600, 1000)) == 270)
        #expect(WindowThumbnails.height(for: .zero) == 270)
        #expect(WindowThumbnails.width == 432 && WindowThumbnails.maxConcurrent == 3)
        #expect(WindowsSettings.gridAvailable(screenRecording: .granted, thumbnails: true))
        #expect(!WindowsSettings.gridAvailable(screenRecording: .granted, thumbnails: false))
        #expect(!WindowsSettings.gridAvailable(screenRecording: .denied, thumbnails: true))
    }

    @Test func settingDefaults() {
        #expect(SettingKey<Bool>.windowsSnapGhost.name == "windows.snapGhost")
        #expect(SettingKey<Bool>.windowsSnapGhost.defaultValue == true)
        #expect(SettingKey<Bool>.windowsThumbnails.name == "windows.thumbnails")
        #expect(SettingKey<Bool>.windowsThumbnails.defaultValue == false)
        #expect(SettingKey<SwitcherStyle>.windowsSwitcherStyle.name == "windows.switcherStyle")
        #expect(SettingKey<SwitcherStyle>.windowsSwitcherStyle.defaultValue == .list)
        #expect(WindowsSettings.thumbnailsCaption
                == "Uses Screen Recording. macOS may show its screen-capture indicator while the switcher is open.")
    }
}

@MainActor @Suite struct SwitcherExtraKeyTests {
    let windows = [FakeSwitchable("front"), FakeSwitchable("previous"), FakeSwitchable("third"), FakeSwitchable("fourth")]
    let presenter = FakePresenter()

    final class Log {
        var refused = 0
        var maximized: [pid_t] = []
        var saved: [SwitcherStyle] = []
    }

    func makeSwitcher(grid: Bool = false, style: SwitcherStyle = .list) -> (WindowSwitcher, Log) {
        let all = rows(["front", "previous", "third", "fourth"])
        let enumerator = FakeEnumerator(all.indices.map { (all[$0], windows[$0] as any SwitchableWindow) })
        let switcher = WindowSwitcher(enumerator: enumerator, presenter: presenter, modifiers: FakeModifiers(held: false))
        let log = Log()
        switcher.gridAvailable = { grid }
        switcher.loadStyle = { style }
        switcher.saveStyle = { log.saved.append($0) }
        switcher.maximize = { log.maximized.append($0) }
        switcher.refused = { log.refused += 1 }
        return (switcher, log)
    }

    @Test func commandWClosesTheSelectedWindowAndSelectsTheNext() {
        let (switcher, log) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)                      // "previous"
        #expect(switcher.handle(.closeWindow))
        #expect(windows[1].closeCount == 1)
        #expect(switcher.model.session?.rows.map(\.title) == ["front", "third", "fourth"])
        #expect(switcher.model.session?.selected?.title == "third")
        #expect(switcher.isOpen)
        // No close button: beep, row stays.
        windows[2].closes = false
        _ = switcher.handle(.closeWindow)
        #expect(log.refused == 1)
        #expect(switcher.model.session?.rows.count == 3)
        #expect(windows.allSatisfy { $0.focusCount == 0 })
    }

    @Test func commandBackspaceClearsATypedFilterBeforeItClosesAnything() {
        let (switcher, _) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        #expect(switcher.handle(.text("th")))
        #expect(switcher.model.session?.filter == "th")
        #expect(switcher.handle(.closeWindow))
        #expect(switcher.model.session?.filter == "")
        #expect(windows.allSatisfy { $0.closeCount == 0 })
        #expect(switcher.handle(.closeWindow))
        #expect(windows.reduce(0) { $0 + $1.closeCount } == 1)
    }

    @Test func closingTheLastRowClosesThePanel() {
        let all = rows(["only"])
        let only = FakeSwitchable("only")
        let switcher = WindowSwitcher(enumerator: FakeEnumerator([(all[0], only)]), presenter: presenter,
                                      modifiers: FakeModifiers(held: false))
        switcher.hotkeyPressed(forward: true)
        _ = switcher.handle(.closeWindow)
        #expect(!switcher.isOpen)
        #expect(only.focusCount == 0)
    }

    @Test func commandMMinimisesAndRestores() {
        let (switcher, log) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        _ = switcher.handle(.minimize)
        #expect(windows[1].minimizeCalls == [true])
        #expect(switcher.model.session?.selected?.isMinimized == true)
        _ = switcher.handle(.minimize)
        #expect(windows[1].minimizeCalls == [true, false])
        #expect(switcher.model.session?.selected?.isMinimized == false)
        windows[1].minimizes = false
        _ = switcher.handle(.minimize)
        #expect(log.refused == 1)
        #expect(switcher.model.session?.selected?.isMinimized == false)
    }

    @Test func commandHHidesTheAppAndDropsItsRows() {
        let (switcher, _) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        _ = switcher.handle(.hideApp)
        #expect(windows[1].hideCount == 1)
        #expect(switcher.model.session?.rows.map(\.title) == ["front", "third", "fourth"])
    }

    @Test func commandReturnSwitchesAndMaximises() {
        let (switcher, log) = makeSwitcher()
        switcher.hotkeyPressed(forward: true)
        _ = switcher.handle(.commitMaximize)
        #expect(windows[1].focusCount == 1)
        #expect(log.maximized == [1])
        #expect(!switcher.isOpen)
    }

    @Test func gridToggleOnlyWhenOffered() {
        let (list, listLog) = makeSwitcher(grid: false, style: .grid)
        list.hotkeyPressed(forward: true)
        #expect(list.model.style == .list)                         // remembered grid, but not offered
        _ = list.handle(.toggleStyle)
        #expect(list.model.style == .list)
        #expect(listLog.refused == 1)
        #expect(listLog.saved.isEmpty)
        list.cancel()

        let (grid, gridLog) = makeSwitcher(grid: true, style: .grid)
        grid.hotkeyPressed(forward: true)
        #expect(grid.model.gridAvailable)
        #expect(grid.model.style == .grid)
        _ = grid.handle(.toggleStyle)
        #expect(grid.model.style == .list)
        #expect(gridLog.saved == [.list])
    }

    @Test func gridArrowsMoveInTwoDimensionsAndTabStillWalks() {
        let (switcher, _) = makeSwitcher(grid: true, style: .grid)
        switcher.hotkeyPressed(forward: true)                      // index 1
        _ = switcher.handle(.right)
        #expect(switcher.model.session?.selectedIndex == 2)
        _ = switcher.handle(.left)
        _ = switcher.handle(.left)
        #expect(switcher.model.session?.selectedIndex == 0)
        _ = switcher.handle(.down)                                 // one row of 4: stays
        #expect(switcher.model.session?.selectedIndex == 0)
        _ = switcher.handle(.tab(backward: true))
        #expect(switcher.model.session?.selectedIndex == 3)
        // In the list, left and right are not used.
        _ = switcher.handle(.toggleStyle)
        #expect(!switcher.handle(.left))
    }

    @Test func presenterDecodesTheExtraKeys() throws {
        func event(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: chars,
                                          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        #expect(SwitcherPanelPresenter.key(for: try event(13, "w", .command)) == .cancel)
        #expect(SwitcherPanelPresenter.key(for: try event(51, "\u{7F}", .command)) == .closeWindow)
        #expect(SwitcherPanelPresenter.key(for: try event(46, "m", .command)) == .minimize)
        #expect(SwitcherPanelPresenter.key(for: try event(4, "h", .command)) == .hideApp)
        #expect(SwitcherPanelPresenter.key(for: try event(5, "g", .command)) == .toggleStyle)
        #expect(SwitcherPanelPresenter.key(for: try event(36, "\r", .command)) == .commitMaximize)
        #expect(SwitcherPanelPresenter.key(for: try event(36, "\r")) == .commit)
        #expect(SwitcherPanelPresenter.key(for: try event(123, "")) == .left)
        #expect(SwitcherPanelPresenter.key(for: try event(124, "")) == .right)
        #expect(SwitcherPanelPresenter.key(for: try event(13, "w")) == .text("w"))
    }

    @Test func listHeightFitsNineRowsAndSectionHeaders() {
        let one = SwitcherPanelPresenter.listHeight(rows: 1, sections: 1)
        let nine = SwitcherPanelPresenter.listHeight(rows: 9, sections: 2)
        let many = SwitcherPanelPresenter.listHeight(rows: 30, sections: 2)
        #expect(nine == many)
        #expect(abs(nine - one - CGFloat(8 * 48 + 24)) < 0.001)
        #expect(SwitcherPanelPresenter.width == 720)
    }
}
