import CoreGraphics
import Foundation

// Window layouts (spec 10.19): a named arrangement of every window on screen, saved as fractions
// of each window's display so it survives a change of resolution. Everything here is pure value
// logic; `WindowLayoutStore` persists it and `WindowLayoutApplier` moves windows.

/// Which display a window was on, by role instead of by identity, so a layout saved at the desk
/// can be applied to the same Mac with the same kind of displays attached later.
enum DisplayRole: Hashable, Sendable, Codable {
    case builtIn
    /// 0 is the main external display (the primary display when that is external, else the
    /// left-most), 1 the next one, and so on.
    case external(Int)

    var key: String {
        switch self {
        case .builtIn: return "builtIn"
        case .external(let n): return "external\(n)"
        }
    }

    init?(key: String) {
        if key == "builtIn" {
            self = .builtIn
        } else if key.hasPrefix("external"), let n = Int(key.dropFirst("external".count)), n >= 0 {
            self = .external(n)
        } else {
            return nil
        }
    }

    init(from decoder: any Decoder) throws {
        let key = try decoder.singleValueContainer().decode(String.self)
        guard let role = DisplayRole(key: key) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown display role \(key)"))
        }
        self = role
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }
}

/// A frame as fractions of a display's visible frame (y from the top, like AX).
struct LayoutFrame: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct LayoutWindow: Codable, Equatable, Sendable {
    var bundleID: String
    /// Position of the window among its app's windows (`kAXWindowsAttribute` order).
    var order: Int
    var display: DisplayRole
    var frame: LayoutFrame
    /// Identify the window when the app has several: the title, and the window number (valid
    /// until the window closes). `order` is only the last resort: the app's own window order
    /// changes whenever a window is raised.
    var title: String? = nil
    var windowNumber: Int? = nil
}

struct WindowLayout: Codable, Equatable, Sendable {
    var name: String
    /// `LayoutMath.signature` of the displays when it was saved.
    var signature: String
    var windows: [LayoutWindow]
    var savedAt: Date?

    var appCount: Int { Set(windows.map(\.bundleID)).count }
}

enum LayoutMath {
    /// `frame` relative to `visible`.
    static func fractions(of frame: CGRect, in visible: CGRect) -> LayoutFrame {
        guard visible.width > 0, visible.height > 0 else { return LayoutFrame(x: 0, y: 0, width: 1, height: 1) }
        return LayoutFrame(x: Double((frame.minX - visible.minX) / visible.width),
                           y: Double((frame.minY - visible.minY) / visible.height),
                           width: Double(frame.width / visible.width),
                           height: Double(frame.height / visible.height))
    }

    /// The frame for `fractions` on `visible`, on whole points and clamped to fit inside it.
    static func frame(_ fractions: LayoutFrame, in visible: CGRect) -> CGRect {
        let w = min(max((CGFloat(fractions.width) * visible.width).rounded(), 1), visible.width)
        let h = min(max((CGFloat(fractions.height) * visible.height).rounded(), 1), visible.height)
        let x = visible.minX + (CGFloat(fractions.x) * visible.width).rounded()
        let y = visible.minY + (CGFloat(fractions.y) * visible.height).rounded()
        return CGRect(x: min(max(x, visible.minX), visible.maxX - w),
                      y: min(max(y, visible.minY), visible.maxY - h), width: w, height: h)
    }

    /// The role of every screen, in the same order as `screens`.
    static func roles(for screens: [AXScreen]) -> [DisplayRole] {
        let builtIn = screens.firstIndex { $0.isBuiltIn }
        var externals = screens.indices.filter { $0 != builtIn }
        // Primary display first when it is external, then left to right, top to bottom.
        let order = ScreenGeometry.displayOrder(screens).filter { $0 != 0 }
        externals = (externals.contains(0) ? [0] : []) + order.filter { externals.contains($0) }
        var result = [DisplayRole](repeating: .builtIn, count: screens.count)
        for (rank, index) in externals.enumerated() { result[index] = .external(rank) }
        return result
    }

    /// The screen to use for a saved role: the same role if attached, else the nearest sensible
    /// one (the last external for a missing external, the main external for a missing built-in
    /// display), else the primary display. nil only when there are no screens.
    static func screenIndex(for role: DisplayRole, roles: [DisplayRole]) -> Int? {
        if let exact = roles.firstIndex(of: role) { return exact }
        guard !roles.isEmpty else { return nil }
        switch role {
        case .external:
            if let last = roles.indices.last(where: { if case .external = roles[$0] { return true } else { return false } }) {
                return last
            }
            return roles.firstIndex(of: .builtIn) ?? 0
        case .builtIn:
            return roles.firstIndex(of: .external(0)) ?? 0
        }
    }

    /// A stable description of the display arrangement: each display's role, size and origin in
    /// AX coordinates, in role order. Equal signatures mean the same arrangement.
    static func signature(_ screens: [AXScreen]) -> String {
        let roles = roles(for: screens)
        let parts = screens.indices.map { i -> (String, String) in
            let f = screens[i].frame
            let text = "\(roles[i].key):\(Int(f.width))x\(Int(f.height))@\(Int(f.minX)),\(Int(f.minY))"
            return (roles[i].key, text)
        }
        return parts.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "|")
    }
}

/// What the layout code needs to know about a window.
struct LayoutWindowInfo: Equatable, Sendable {
    var bundleID: String
    var order: Int
    var frame: CGRect?
    var isOnScreen: Bool
    var isMinimized: Bool
    var title: String = ""
    var windowNumber: Int? = nil
}

/// Which live window a saved layout entry means. Pure.
enum LayoutMatcher {
    /// The index in `live` of the window for `entry`, never one already in `claimed`. Order of
    /// preference: the same window number; the same title (the nearest to `savedFrame` among
    /// equals); the same position among the app's windows. nil when the app has no such window.
    static func match(_ entry: LayoutWindow, savedFrame: (LayoutWindow) -> CGRect?, in live: [LayoutWindowInfo],
                      claimed: Set<Int>) -> Int? {
        let candidates = live.indices.filter { live[$0].bundleID == entry.bundleID && !claimed.contains($0) }
        if let number = entry.windowNumber,
           let hit = candidates.first(where: { live[$0].windowNumber == number }) {
            return hit
        }
        if let title = entry.title, !title.isEmpty {
            let sameTitle = candidates.filter { live[$0].title == title }
            if sameTitle.count == 1 { return sameTitle[0] }
            if sameTitle.count > 1 {
                guard let saved = savedFrame(entry) else { return sameTitle[0] }
                return sameTitle.min { distance(live[$0].frame, saved) < distance(live[$1].frame, saved) }
            }
        }
        return candidates.first { live[$0].order == entry.order }
    }

    /// Where the entry's frame lands on the display it names (for comparing against live frames).
    static func screenIndexFrame(_ entry: LayoutWindow, roles: [DisplayRole], screens: [AXScreen]) -> CGRect? {
        guard let index = LayoutMath.screenIndex(for: entry.display, roles: roles), screens.indices.contains(index)
        else { return nil }
        return LayoutMath.frame(entry.frame, in: screens[index].visibleFrame)
    }

    private static func distance(_ a: CGRect?, _ b: CGRect) -> CGFloat {
        guard let a else { return .infinity }
        return abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

@MainActor protocol LayoutWindowEnumerating: AnyObject {
    /// Every window of every regular app, with the window to act on. Order within an app is the
    /// app's own window order, so a saved `order` finds the same window again.
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)]
}

enum LayoutCapture {
    /// The layout for the windows that are on screen now (visible, not minimized).
    static func capture(name: String, windows: [LayoutWindowInfo], screens: [AXScreen], now: Date = Date()) -> WindowLayout {
        let roles = LayoutMath.roles(for: screens)
        var entries: [LayoutWindow] = []
        for window in windows where window.isOnScreen && !window.isMinimized {
            guard let frame = window.frame, let index = ScreenGeometry.screenIndex(for: frame, in: screens) else {
                continue
            }
            entries.append(LayoutWindow(bundleID: window.bundleID, order: window.order, display: roles[index],
                                        frame: LayoutMath.fractions(of: frame, in: screens[index].visibleFrame),
                                        title: window.title.isEmpty ? nil : window.title,
                                        windowNumber: window.windowNumber))
        }
        return WindowLayout(name: name, signature: LayoutMath.signature(screens), windows: entries, savedAt: now)
    }
}

struct LayoutApplyResult: Equatable, Sendable {
    /// Windows placed.
    var moved = 0
    /// Entries skipped: the app is not running, it has no such window, or the window cannot be moved.
    var skipped = 0
    /// The display arrangement differs from the one the layout was saved on.
    var arrangementChanged = false
}

/// Moves windows to a saved layout through the snapper's apply path (position, size, position,
/// read back). Acts once, when asked: no animation, no observers, never launches an app.
@MainActor final class WindowLayoutApplier {
    private let enumerator: any LayoutWindowEnumerating
    private let screens: any ScreenProviding

    init(enumerator: any LayoutWindowEnumerating, screens: any ScreenProviding) {
        self.enumerator = enumerator
        self.screens = screens
    }

    /// Windows `LayoutCapture` would record now.
    func captureInfo() -> [LayoutWindowInfo] { enumerator.enumerateForLayout().map(\.info) }

    func currentScreens() -> [AXScreen] { ScreenGeometry.axScreens(screens.screens) }

    func capture(name: String) -> WindowLayout {
        LayoutCapture.capture(name: name, windows: captureInfo(), screens: currentScreens())
    }

    @discardableResult
    func apply(_ layout: WindowLayout) -> LayoutApplyResult { applyRecordingMoves(layout).result }

    /// `apply`, plus every moved window's frame before and after (one snap ghost each) and the
    /// windows themselves with the frame each had, so a caller can put every one of them back.
    func applyRecordingMoves(_ layout: WindowLayout)
        -> (result: LayoutApplyResult, moves: [WindowMove], windows: [(window: any SnappableWindow, from: CGRect)]) {
        var moves: [WindowMove] = []
        var touched: [(window: any SnappableWindow, from: CGRect)] = []
        var claimed = Set<Int>()
        var result = LayoutApplyResult()
        let axScreens = currentScreens()
        let roles = LayoutMath.roles(for: axScreens)
        result.arrangementChanged = LayoutMath.signature(axScreens) != layout.signature
        let live = enumerator.enumerateForLayout()
        let infos = live.map(\.info)
        for entry in layout.windows {
            guard let screenIndex = LayoutMath.screenIndex(for: entry.display, roles: roles),
                  let matched = LayoutMatcher.match(entry, savedFrame: { e in
                      LayoutMatcher.screenIndexFrame(e, roles: roles, screens: axScreens)
                  }, in: infos, claimed: claimed),
                  let current = live[matched].window.frame()
            else {
                result.skipped += 1
                continue
            }
            claimed.insert(matched)
            let window = live[matched].window
            let visible = axScreens[screenIndex].visibleFrame
            let target = LayoutMath.frame(entry.frame, in: visible)
            let resize = window.canSetSize && target.size != current.size
            guard !window.isFullScreen, window.canSetPosition
            else {
                result.skipped += 1
                continue
            }
            if let placed = WindowSnapper.place(window, target: target, visible: visible, resize: resize) {
                result.moved += 1
                if !SnapGeometry.matches(placed, current) {
                    moves.append(WindowMove(from: current, to: placed))
                    touched.append((window, current))
                }
            } else {
                result.skipped += 1
            }
        }
        return (result, moves, touched)
    }
}
