import AppKit
import QalmCore

// Builds `MiniScreenSpec`s (design spec 4.1) from permission-free data: screen frames, the
// desktop picture path, CG window bounds and owner PIDs (never titles, never pixels), and the
// target window's AX frame. The geometry is pure and tested; the live sources sit behind
// `MiniScreenSourcing`. Budget: one CG window list call per build, ≤ 2 ms.

/// What AppKit tells about a display beyond its frames.
struct ScreenDetails: Equatable, Sendable {
    /// `NSScreen.localizedName`.
    var name: String?
    /// Camera housing as a unit rect of the display (top-left origin), from `safeAreaInsets` and
    /// the auxiliary top areas.
    var notch: CGRect?
    /// `NSWorkspace.desktopImageURL(for:)`, as a path.
    var wallpaperPath: String?

    init(name: String? = nil, notch: CGRect? = nil, wallpaperPath: String? = nil) {
        self.name = name
        self.notch = notch
        self.wallpaperPath = wallpaperPath
    }
}

/// One on-screen window from `CGWindowListCopyWindowInfo`: layer 0, front to back.
struct CGWindowEntry: Equatable, Sendable {
    var pid: pid_t
    var windowNumber: UInt32
    /// CG global coordinates (the AX space).
    var frame: CGRect
}

@MainActor protocol MiniScreenSourcing: AnyObject {
    /// AppKit screens, primary first.
    var screens: [ScreenInfo] { get }
    /// Parallel to `screens`.
    func details() -> [ScreenDetails]
    /// Layer-0 windows on screen, front to back, qalm's own excluded.
    func onScreenWindows() -> [CGWindowEntry]
    /// The owning app's bundle path, for its icon.
    func bundlePath(for pid: pid_t) -> String?
}

enum MiniScreenBuilder {
    /// How close a CG window must be to the target's AX frame to be the same window.
    static let matchTolerance: CGFloat = 2

    /// The display whose frame holds the AX rect's centre (or overlaps it most).
    static func screenIndex(for axRect: CGRect, screens: [ScreenInfo]) -> Int? {
        ScreenGeometry.screenIndex(for: axRect, in: ScreenGeometry.axScreens(screens))
    }

    /// The spec of display `index`. `windows` are front to back (as CG lists them); `target` and
    /// `ghost` are AX rects. Windows centred on other displays are left out; the CG window that
    /// matches `target` is drawn as the target, and a target CG does not list is added in front.
    static func spec(screenAt index: Int, screens: [ScreenInfo], details: ScreenDetails? = nil,
                     windows: [CGWindowEntry] = [], bundlePath: (pid_t) -> String? = { _ in nil },
                     target: CGRect? = nil, ghost: CGRect? = nil) -> MiniScreenSpec? {
        let axScreens = ScreenGeometry.axScreens(screens)
        guard axScreens.indices.contains(index) else { return nil }
        let display = axScreens[index]
        let frame = display.frame
        guard frame.width > 0, frame.height > 0 else { return nil }

        var drawn: [MiniScreenSpec.Window] = []
        var targetMatched = false
        for window in windows.reversed() {             // back to front
            guard ScreenGeometry.screenIndex(for: window.frame, in: axScreens) == index else { continue }
            var emphasis = MiniScreenSpec.Window.Emphasis.normal
            if let target, !targetMatched, SnapGeometry.matches(window.frame, target, tolerance: matchTolerance) {
                emphasis = .target
                targetMatched = true
            }
            drawn.append(MiniScreenSpec.Window(frame: MiniScreenSpec.unitRect(window.frame, in: frame),
                                               iconPath: bundlePath(window.pid), emphasis: emphasis))
        }
        if let target, !targetMatched {
            drawn.append(MiniScreenSpec.Window(frame: MiniScreenSpec.unitRect(target, in: frame), emphasis: .target))
        }
        if let i = drawn.firstIndex(where: { $0.emphasis == .target }), i != drawn.count - 1 {
            // The target is the focused window: frontmost.
            drawn.append(drawn.remove(at: i))
        }
        return MiniScreenSpec(aspect: frame.width / frame.height,
                              visible: MiniScreenSpec.unitRect(display.visibleFrame, in: frame),
                              notch: details?.notch, wallpaperPath: details?.wallpaperPath, windows: drawn,
                              ghost: ghost.map { MiniScreenSpec.unitRect($0, in: frame) }, name: details?.name)
    }

    /// The camera housing as a unit rect: the gap between the two auxiliary top areas, as tall
    /// as the top safe-area inset. Areas may be global or screen-local; both are handled. nil
    /// without a notch.
    static func notchUnit(frame: CGRect, safeAreaTop: CGFloat, leftArea: CGRect?, rightArea: CGRect?) -> CGRect? {
        guard safeAreaTop > 0, frame.width > 0, frame.height > 0, let left = leftArea, let right = rightArea,
              !left.isEmpty, !right.isEmpty else { return nil }
        // Global areas start at or after the screen's own x; local ones start at 0.
        let global = frame.minX != 0 && left.minX >= frame.minX - 1
        let originX = global ? frame.minX : 0
        let x0 = left.maxX - originX, x1 = right.minX - originX
        guard x1 > x0 else { return nil }
        return CGRect(x: x0 / frame.width, y: 0, width: (x1 - x0) / frame.width, height: safeAreaTop / frame.height)
    }

    /// The switcher's position glyph: the window's display without wallpaper and the window
    /// filled as the ghost. A window with no frame or display shows the bare display.
    static func positionGlyph(frame: CGRect?, screens: [ScreenInfo]) -> MiniScreenSpec {
        guard let frame, let index = screenIndex(for: frame, screens: screens),
              var spec = spec(screenAt: index, screens: screens, ghost: frame) else {
            return .placeholder
        }
        spec.wallpaperPath = nil
        spec.notch = nil
        return spec
    }

    /// One spec per display a layout uses, in role order, with each saved window at its
    /// fractions. Apps that are not running are dimmed. Displays not attached now are drawn
    /// 16:10 with a 3% menu bar.
    static func layoutSpecs(_ layout: WindowLayout, screens: [ScreenInfo],
                            iconPath: (String) -> String? = { _ in nil },
                            isRunning: (String) -> Bool = { _ in true }) -> [MiniScreenSpec] {
        let axScreens = ScreenGeometry.axScreens(screens)
        let roles = LayoutMath.roles(for: axScreens)
        var order: [DisplayRole] = []
        for window in layout.windows where !order.contains(window.display) { order.append(window.display) }
        return order.map { role in
            let attached = roles.firstIndex(of: role)
            let frame = attached.map { axScreens[$0].frame } ?? CGRect(x: 0, y: 0, width: 1600, height: 1000)
            let visible = attached.map { axScreens[$0].visibleFrame }
                ?? CGRect(x: 0, y: 30, width: 1600, height: 970)
            let windows = layout.windows.filter { $0.display == role }.map { entry -> MiniScreenSpec.Window in
                let rect = LayoutMath.frame(entry.frame, in: visible)
                return MiniScreenSpec.Window(frame: MiniScreenSpec.unitRect(rect, in: frame),
                                             iconPath: iconPath(entry.bundleID),
                                             emphasis: isRunning(entry.bundleID) ? .normal : .dimmed)
            }
            return MiniScreenSpec(aspect: frame.width / max(frame.height, 1),
                                  visible: MiniScreenSpec.unitRect(visible, in: frame), windows: windows,
                                  name: role == .builtIn ? "Built-in display" : "External display \(Self.ordinal(role))")
        }
    }

    /// "5 windows in 3 apps · saved 28 Nov".
    static func layoutCaption(_ layout: WindowLayout, now: Date = Date()) -> [String] {
        let count = layout.windows.count, apps = layout.appCount
        var line = "\(count) \(count == 1 ? "window" : "windows") in \(apps) \(apps == 1 ? "app" : "apps")"
        if let saved = layout.savedAt {
            line += " · saved " + saved.formatted(.dateTime.day().month(.abbreviated))
        }
        return [line]
    }

    private static func ordinal(_ role: DisplayRole) -> String {
        if case .external(let n) = role { return "\(n + 1)" }
        return ""
    }
}

// MARK: - Live

/// The screens, wallpapers and CG window list of this Mac.
@MainActor final class LiveMiniScreenSources: MiniScreenSourcing {
    private let screenProvider: LiveScreenProvider

    init(screens: LiveScreenProvider = LiveScreenProvider()) {
        self.screenProvider = screens
    }

    var screens: [ScreenInfo] { screenProvider.screens }

    func details() -> [ScreenDetails] {
        NSScreen.screens.map { screen in
            ScreenDetails(name: screen.localizedName,
                          notch: MiniScreenBuilder.notchUnit(frame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                                                             leftArea: screen.auxiliaryTopLeftArea,
                                                             rightArea: screen.auxiliaryTopRightArea),
                          wallpaperPath: NSWorkspace.shared.desktopImageURL(for: screen)?.path)
        }
    }

    func onScreenWindows() -> [CGWindowEntry] { CGWindowList.onScreen() }

    /// Looked up each time: nothing is kept between panels.
    func bundlePath(for pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleURL?.path
    }
}

enum CGWindowList {
    /// Layer-0 windows on screen, front to back: owner PID, window number and bounds only (no
    /// titles, so no Screen Recording). qalm's own windows and fully transparent ones are skipped.
    static func onScreen(pids: Set<pid_t>? = nil) -> [CGWindowEntry] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != own,
                  pids.map({ $0.contains(pid) }) ?? true,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { return nil }
            return CGWindowEntry(pid: pid, windowNumber: number, frame: bounds)
        }
    }
}

/// Builds the spec of the target window's display for the command bar and the picker.
@MainActor final class MiniScreenFactory {
    private let sources: any MiniScreenSourcing
    private let windows: any WindowProviding

    init(sources: any MiniScreenSourcing, windows: any WindowProviding) {
        self.sources = sources
        self.windows = windows
    }

    /// The AX frame of the focused window of `pid` (nil: frontmost app), when Accessibility allows.
    func targetFrame(pid: pid_t?) -> CGRect? { windows.focusedWindow(of: pid)?.frame() }

    /// The display under `target` (or the primary display) with every on-screen window and the
    /// ghost. `target` nil draws screen chrome and the ghost only.
    func spec(target: CGRect?, ghost: CGRect?, screenIndex: Int? = nil,
              includeWindows: Bool = true) -> MiniScreenSpec? {
        let screens = sources.screens
        guard !screens.isEmpty else { return nil }
        let index = screenIndex ?? target.flatMap { MiniScreenBuilder.screenIndex(for: $0, screens: screens) } ?? 0
        let details = sources.details()
        let windows = includeWindows ? sources.onScreenWindows() : []
        return MiniScreenBuilder.spec(screenAt: index, screens: screens,
                                      details: details.indices.contains(index) ? details[index] : nil,
                                      windows: windows, bundlePath: { [sources] in sources.bundlePath(for: $0) },
                                      target: target, ghost: ghost)
    }

    var screens: [ScreenInfo] { sources.screens }
    var details: [ScreenDetails] { sources.details() }
}
