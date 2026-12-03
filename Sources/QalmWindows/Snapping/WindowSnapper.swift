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
    /// Same underlying window (for the half-key cycle and the restore frame).
    func isSameWindow(as other: any SnappableWindow) -> Bool
    /// Runs a group of position and size changes. The live window uses this to switch off the
    /// app's animated AX frame changes for the duration, then restore them.
    func performFrameChanges(_ changes: () -> Void)
}

@MainActor protocol WindowProviding: AnyObject {
    /// The focused window of the frontmost app (`kAXFocusedWindowAttribute`), with a sheet
    /// resolved to the window it is attached to.
    func focusedWindow() -> (any SnappableWindow)?
    /// The focused window of the app with process ID `pid`; nil means the frontmost app. The
    /// command bar never activates qalm, so it names the app that was frontmost when the bar
    /// opened instead of relying on `NSWorkspace.frontmostApplication`.
    func focusedWindow(of pid: pid_t?) -> (any SnappableWindow)?
}

extension WindowProviding {
    /// Providers that only know the frontmost app keep working.
    func focusedWindow(of pid: pid_t?) -> (any SnappableWindow)? { focusedWindow() }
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
    /// `windows.restore` on a window qalm has not snapped, or whose restore frame was used.
    case noRestoreFrame

    /// What to tell the user: a plain sentence and, where there is one, the next step.
    var message: String {
        switch self {
        case .noFocusedWindow: "There is no window to move. Click a window first."
        case .fullScreen: "Full-screen windows can't be moved. Leave full screen first."
        case .notSettable: "This window can't be resized."
        case .noScreen: "qalm can't tell which display this window is on."
        case .singleDisplay: "There is only one display to move this window to."
        case .noRestoreFrame: "qalm hasn't moved this window, so there is nothing to restore."
        }
    }
}

enum SnapOutcome: Equatable, Sendable {
    /// The window's frame after the move, as read back from the app, and the frame it had just
    /// before (the snap ghost travels from there). `from` is nil for callers that do not know it.
    case placed(frame: CGRect, from: CGRect? = nil)
    case refused(SnapRefusal)

    /// Two outcomes are equal when they place the window at the same frame or refuse for the same
    /// reason; the pre-snap frame is decoration for the ghost and takes no part.
    static func == (lhs: SnapOutcome, rhs: SnapOutcome) -> Bool {
        switch (lhs, rhs) {
        case let (.placed(a, _), .placed(b, _)): return a == b
        case let (.refused(a), .refused(b)): return a == b
        default: return false
        }
    }

    /// The placed frame, nil for a refusal.
    var placedFrame: CGRect? {
        if case .placed(let frame, _) = self { return frame }
        return nil
    }
}

/// What the keys, the command bar and the verbs ask the snapper to do.
enum WindowCommand: Equatable, Sendable {
    case snap(SnapAction)
    case restore

    var title: String {
        switch self {
        case .snap(let action): return action.title
        case .restore: return "Restore"
        }
    }
}

/// Applies `SnapAction`s to a window. Acts only when called (a hotkey fired, a command ran) and
/// keeps no observers. State, per recently snapped window: the last frame qalm set (to cycle the
/// side halves and to tell a snapped window from one moved by hand) and the frame the window had
/// before qalm first touched it, its restore frame (spec 2.6). All in memory, at most `capacity`
/// windows (least recently used goes first); a window whose element stops answering is forgotten.
@MainActor final class WindowSnapper {
    static let capacity = 32
    /// How close to the maximized frame a window must be for Maximize to put it back.
    static let restoreTolerance: CGFloat = 2

    private struct Entry {
        var window: any SnappableWindow
        var restoreFrame: CGRect?
        var lastAction: SnapAction?
        var lastStep = 0
        var lastFrame: CGRect?
    }

    private let windows: any WindowProviding
    private let screens: any ScreenProviding
    /// Least recently used first.
    private var entries: [Entry] = []

    init(windows: any WindowProviding, screens: any ScreenProviding) {
        self.windows = windows
        self.screens = screens
    }

    func reset() { entries = [] }

    /// Windows currently remembered.
    var trackedWindowCount: Int { entries.count }

    /// Whether a restore frame is held for the window.
    func hasRestoreFrame(for window: any SnappableWindow) -> Bool {
        entry(for: window)?.restoreFrame != nil
    }

    @discardableResult
    func perform(_ command: WindowCommand, pid: pid_t? = nil) -> SnapOutcome {
        switch command {
        case .snap(let action): return perform(action, pid: pid)
        case .restore: return restore(pid: pid)
        }
    }

    @discardableResult
    func perform(_ action: SnapAction, pid: pid_t? = nil) -> SnapOutcome {
        guard let window = windows.focusedWindow(of: pid), let current = window.frame() else {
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
        pruneInvalid()
        let known = entry(for: window)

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
            if let known, let lastAction = known.lastAction, let lastFrame = known.lastFrame {
                step = SnapGeometry.cycleStep(action: action, previous: (lastAction, known.lastStep, lastFrame),
                                              current: current)
            }
            target = SnapGeometry.frame(for: action, step: step, window: current, visible: visible)
        }

        // Maximize on a maximized window that has a restore frame puts the window back.
        if action == .maximize, let restoreFrame = known?.restoreFrame,
           SnapGeometry.matches(current, target, tolerance: Self.restoreTolerance) {
            return put(window, at: restoreFrame, from: current, axScreens: axScreens, fallback: visible)
        }

        // A frame qalm did not set becomes the restore frame; one it set leaves it alone.
        var restoreFrame = known?.restoreFrame
        if !isSetByQalm(current, known), !SnapGeometry.matches(current, target, tolerance: Self.restoreTolerance) {
            restoreFrame = current
        }

        let resize = window.canSetSize && target.size != current.size
        let result = WindowSnapper.place(window, target: target, visible: visible, resize: resize) ?? target
        remember(Entry(window: window, restoreFrame: restoreFrame, lastAction: action, lastStep: step,
                       lastFrame: result))
        return .placed(frame: result, from: current)
    }

    /// `windows.restore`: the window goes back to the frame it had before qalm first snapped it.
    @discardableResult
    func restore(pid: pid_t? = nil) -> SnapOutcome {
        guard let window = windows.focusedWindow(of: pid), let current = window.frame() else {
            return .refused(.noFocusedWindow)
        }
        if window.isFullScreen { return .refused(.fullScreen) }
        pruneInvalid()
        guard let restoreFrame = entry(for: window)?.restoreFrame else { return .refused(.noRestoreFrame) }
        let axScreens = ScreenGeometry.axScreens(screens.screens)
        guard let screenIndex = ScreenGeometry.screenIndex(for: current, in: axScreens) else {
            return .refused(.noScreen)
        }
        return put(window, at: restoreFrame, from: current, axScreens: axScreens,
                   fallback: axScreens[screenIndex].visibleFrame)
    }

    /// The snap picker's Esc: puts `window` back at `frame` (the frame it had when the picker
    /// opened). A restore frame qalm held from before keeps; one the picker session created (it
    /// equals `frame`) is forgotten, along with the half-key cycle.
    @discardableResult
    func revert(_ window: any SnappableWindow, to frame: CGRect) -> SnapOutcome {
        guard let current = window.frame() else { return .refused(.noFocusedWindow) }
        if window.isFullScreen { return .refused(.fullScreen) }
        guard window.canSetPosition, window.canSetSize || frame.size == current.size else {
            return .refused(.notSettable)
        }
        let axScreens = ScreenGeometry.axScreens(screens.screens)
        guard let index = ScreenGeometry.screenIndex(for: frame, in: axScreens) else { return .refused(.noScreen) }
        let resize = window.canSetSize && frame.size != current.size
        let result = WindowSnapper.place(window, target: frame, visible: axScreens[index].visibleFrame,
                                         resize: resize) ?? frame
        if var known = entry(for: window) {
            if let restore = known.restoreFrame, SnapGeometry.matches(restore, frame, tolerance: Self.restoreTolerance) {
                entries.removeAll { $0.window.isSameWindow(as: window) }
            } else {
                known.lastAction = nil
                known.lastStep = 0
                known.lastFrame = result
                remember(known)
            }
        }
        return .placed(frame: result, from: current)
    }

    // MARK: - Restore bookkeeping

    /// Puts the window at its restore frame and forgets the entry.
    private func put(_ window: any SnappableWindow, at frame: CGRect, from current: CGRect,
                     axScreens: [AXScreen], fallback: CGRect) -> SnapOutcome {
        guard window.canSetPosition, window.canSetSize || frame.size == current.size else {
            return .refused(.notSettable)
        }
        let visible = ScreenGeometry.screenIndex(for: frame, in: axScreens).map { axScreens[$0].visibleFrame }
            ?? fallback
        let resize = window.canSetSize && frame.size != current.size
        let result = WindowSnapper.place(window, target: frame, visible: visible, resize: resize) ?? frame
        entries.removeAll { $0.window.isSameWindow(as: window) }
        return .placed(frame: result, from: current)
    }

    private func isSetByQalm(_ current: CGRect, _ entry: Entry?) -> Bool {
        guard let last = entry?.lastFrame else { return false }
        return SnapGeometry.matches(last, current, tolerance: 2)
    }

    private func entry(for window: any SnappableWindow) -> Entry? {
        entries.first { $0.window.isSameWindow(as: window) }
    }

    /// Moves the window's entry to the most recently used end, evicting the oldest past `capacity`.
    private func remember(_ entry: Entry) {
        entries.removeAll { $0.window.isSameWindow(as: entry.window) }
        entries.append(entry)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    /// A window whose element no longer answers is gone (closed, app quit): forget it.
    private func pruneInvalid() {
        entries.removeAll { $0.window.frame() == nil }
    }

    // MARK: - Applying a frame

    /// Position, size, position again (some apps clamp the size against the old position), then
    /// read back and re-anchor if the app chose a different size. Window layouts use this too.
    static func place(_ window: any SnappableWindow, target: CGRect, visible: CGRect,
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
