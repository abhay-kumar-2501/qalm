import CoreGraphics

/// A window that can be moved and resized. Frames are in AX coordinates. The live
/// implementation wraps an `AXUIElement`; tests use fakes.
@MainActor protocol SnappableWindow: AnyObject {
    /// Current frame, or nil if the app did not answer.
    func frame() -> CGRect?
    /// `AXFullScreen`: the window is in native full screen.
    var isFullScreen: Bool { get }
    var canSetPosition: Bool { get }
    var canSetSize: Bool { get }
    @discardableResult func setPosition(_ origin: CGPoint) -> Bool
    @discardableResult func setSize(_ size: CGSize) -> Bool
    /// Same underlying window (for the half-key cycle).
    func isSameWindow(as other: any SnappableWindow) -> Bool
    /// Runs a group of position and size changes. The live window uses this to switch off the
    /// app's animated AX frame changes for the duration, then restore them.
    func performFrameChanges(_ changes: () -> Void)
}

@MainActor protocol WindowProviding: AnyObject {
    /// The focused window of the frontmost app (`kAXFocusedWindowAttribute`), with a sheet
    /// resolved to the window it is attached to.
    func focusedWindow() -> (any SnappableWindow)?
}

@MainActor protocol ScreenProviding: AnyObject {
    /// `NSScreen.screens` in AppKit coordinates, primary display first.
    var screens: [ScreenInfo] { get }
}

enum SnapRefusal: Equatable, Sendable {
    case noFocusedWindow
    case fullScreen
    case notSettable
    case noScreen
    case singleDisplay
}

enum SnapOutcome: Equatable, Sendable {
    /// The window's frame after the move, as read back from the app.
    case placed(CGRect)
    case refused(SnapRefusal)
}

/// Applies `SnapAction`s to the focused window. Acts only when called (a hotkey fired); keeps
/// no observers. The only state is the last snap, for cycling the half widths.
@MainActor final class WindowSnapper {
    private let windows: any WindowProviding
    private let screens: any ScreenProviding
    private var last: (window: any SnappableWindow, action: SnapAction, step: Int, frame: CGRect)?

    init(windows: any WindowProviding, screens: any ScreenProviding) {
        self.windows = windows
        self.screens = screens
    }

    func reset() { last = nil }

    @discardableResult
    func perform(_ action: SnapAction) -> SnapOutcome {
        guard let window = windows.focusedWindow(), let current = window.frame() else {
            return .refused(.noFocusedWindow)
        }
        if window.isFullScreen { return .refused(.fullScreen) }
        guard window.canSetPosition, !action.resizes || window.canSetSize else {
            return .refused(.notSettable)
        }
        let axScreens = ScreenGeometry.axScreens(screens.screens)
        guard let screenIndex = ScreenGeometry.screenIndex(for: current, in: axScreens) else {
            return .refused(.noScreen)
        }

        let visible: CGRect
        let target: CGRect
        var step = 0
        if let offset = action.displayOffset {
            guard let destination = ScreenGeometry.neighbour(of: screenIndex, offset: offset, in: axScreens) else {
                return .refused(.singleDisplay)
            }
            visible = axScreens[destination].visibleFrame
            target = SnapGeometry.moved(current, from: axScreens[screenIndex].visibleFrame, to: visible)
        } else {
            visible = axScreens[screenIndex].visibleFrame
            if let last, last.window.isSameWindow(as: window) {
                step = SnapGeometry.cycleStep(action: action, previous: (last.action, last.step, last.frame),
                                              current: current)
            }
            target = SnapGeometry.frame(for: action, step: step, window: current, visible: visible)
        }

        let resize = window.canSetSize && target.size != current.size
        let result = apply(target, to: window, visible: visible, resize: resize) ?? target
        last = (window, action, step, result)
        return .placed(result)
    }

    /// Position, size, position again (some apps clamp the size against the old position),
    /// then read back and re-anchor if the app chose a different size.
    private func apply(_ target: CGRect, to window: any SnappableWindow, visible: CGRect,
                       resize: Bool) -> CGRect? {
        var actual: CGRect?
        window.performFrameChanges {
            window.setPosition(target.origin)
            if resize {
                window.setSize(target.size)
                window.setPosition(target.origin)
            }
            actual = window.frame()
            if let frame = actual, !SnapGeometry.matches(frame, target) {
                let origin = SnapGeometry.anchoredOrigin(target: target, actualSize: frame.size, visible: visible)
                if abs(origin.x - frame.minX) > 0.5 || abs(origin.y - frame.minY) > 0.5 {
                    window.setPosition(origin)
                    actual = window.frame()
                }
            }
        }
        return actual
    }
}
