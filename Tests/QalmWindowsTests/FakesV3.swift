import AppKit
import QalmCore
@testable import QalmWindows

// Fakes for the ghost, the snap picker and the mini screen sources (design spec 4).

@MainActor final class FakeGhost: SnapGhostPresenting {
    struct Shown: Equatable { var from: CGRect?; var to: CGRect; var delay: TimeInterval }
    private(set) var shown: [Shown] = []
    private(set) var hideCount = 0
    func show(from: CGRect?, to: CGRect, delay: TimeInterval) { shown.append(Shown(from: from, to: to, delay: delay)) }
    func hide() { hideCount += 1 }
}

@MainActor final class FakePickerPresenter: SnapPickerPresenting {
    private(set) var shown: [SnapPickerController] = []
    private(set) var hideCount = 0
    private(set) var visible = false
    func show(_ controller: SnapPickerController, near frame: CGRect?) {
        shown.append(controller)
        visible = true
    }
    func hide() {
        hideCount += 1
        visible = false
    }
    var isVisible: Bool { visible }
}

/// The target app's windows; focusing one makes it the provider's focused window for `pid`.
@MainActor final class FakePickerWindows: PickerWindowSourcing {
    let provider: FakeWindowProvider
    var windows: [PickerWindow]
    var focused: Int?
    private(set) var focusCalls = 0

    init(provider: FakeWindowProvider, windows: [(FakeWindow, String)], focused: Int? = 0) {
        self.provider = provider
        self.windows = windows.map { PickerWindow(window: $0.0, title: $0.1) }
        self.focused = focused
    }

    func windows(of pid: pid_t?) -> (windows: [PickerWindow], focusedIndex: Int?) { (windows, focused) }

    func focus(_ window: any SnappableWindow, pid: pid_t?) {
        focusCalls += 1
        guard let fake = window as? FakeWindow else { return }
        if let pid { provider.windowsByPID[pid] = fake } else { provider.window = fake }
        focused = windows.firstIndex { $0.window === fake }
    }

    func appInfo(pid: pid_t?) -> (name: String, bundlePath: String?) { ("TextEdit", nil) }
}

@MainActor final class FakeMiniSources: MiniScreenSourcing {
    var screens: [ScreenInfo]
    var screenDetails: [ScreenDetails]
    var windows: [CGWindowEntry]
    var paths: [pid_t: String]
    private(set) var windowListCalls = 0

    init(screens: [ScreenInfo], details: [ScreenDetails] = [], windows: [CGWindowEntry] = [],
         paths: [pid_t: String] = [:]) {
        self.screens = screens
        self.screenDetails = details.isEmpty ? screens.indices.map { ScreenDetails(name: "Display \($0 + 1)") } : details
        self.windows = windows
        self.paths = paths
    }

    func details() -> [ScreenDetails] { screenDetails }
    func onScreenWindows() -> [CGWindowEntry] {
        windowListCalls += 1
        return windows
    }
    func bundlePath(for pid: pid_t) -> String? { paths[pid] }
}

/// Records the picker's feature calls; `perform` runs a real snapper on fakes.
@MainActor final class PickerHarness {
    let window: FakeWindow
    let other: FakeWindow
    let provider: FakeWindowProvider
    let screens: FakeScreens
    let snapper: WindowSnapper
    let source: FakePickerWindows
    var layouts: [String] = ["Desk", "Writing"]
    /// What applying a layout moved: the windows and their frames before.
    var layoutMoves: [(window: any SnappableWindow, from: CGRect)] = []
    private(set) var performed: [WindowCommand] = []
    private(set) var applied: [String] = []
    private(set) var saved: [WindowLayout] = []
    private(set) var beeps = 0
    private(set) var closes = 0
    var capture: WindowLayout? = WindowLayout(name: "", signature: "s", windows: [
        LayoutWindow(bundleID: "a", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 1, height: 1)),
    ], savedAt: nil)

    init(frame: CGRect = rect(100, 100, 800, 600), screens: [ScreenInfo] = Layouts.single, fullScreen: Bool = false) {
        window = FakeWindow(frame)
        window.isFullScreen = fullScreen
        other = FakeWindow(rect(200, 200, 500, 400))
        provider = FakeWindowProvider(window)
        self.screens = FakeScreens(screens)
        snapper = WindowSnapper(windows: provider, screens: self.screens)
        source = FakePickerWindows(provider: provider, windows: [(window, "Notes.txt"), (other, "Draft.txt")])
    }

    func makeController() -> SnapPickerController {
        let actions = SnapPickerActions(
            perform: { [unowned self] command, pid in
                self.performed.append(command)
                let outcome = self.snapper.perform(command, pid: pid)
                if case .refused = outcome { self.beeps += 1 }
                return outcome
            },
            revert: { [unowned self] window, frame in self.snapper.revert(window, to: frame) },
            layoutNames: { [unowned self] in self.layouts },
            applyLayout: { [unowned self] name in self.applied.append(name); return self.layoutMoves },
            captureLayout: { [unowned self] in self.capture },
            saveLayout: { [unowned self] layout in
                self.saved.append(layout)
                self.layouts.append(layout.name)
                return true
            },
            suggestedLayoutName: { "Layout 1" },
            layoutPreview: { _ in MiniScreenSpec(aspect: 1.6) },
            beep: { [unowned self] in self.beeps += 1 })
        let screens = self.screens
        return SnapPickerController(
            pid: nil, source: source, actions: actions, screens: { screens.screens },
            specBuilder: { target, ghost in
                MiniScreenBuilder.spec(screenAt: target.flatMap { MiniScreenBuilder.screenIndex(for: $0, screens: screens.screens) } ?? 0,
                                       screens: screens.screens, target: target, ghost: ghost)
            },
            displayNames: screens.screens.indices.map { "Display \($0 + 1)" },
            close: { [unowned self] in self.closes += 1 })
    }
}
