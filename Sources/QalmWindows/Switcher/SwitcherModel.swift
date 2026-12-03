import CoreGraphics
import Foundation
import QalmCore
import Observation

/// A window as `CGWindowListCopyWindowInfo` reports it: layer 0, in front-to-back order.
/// Only process ID, window number and bounds are read; window titles are not, so no Screen
/// Recording is needed.
struct OnScreenWindow: Equatable, Sendable {
    var pid: pid_t
    var frame: CGRect          // CG global coordinates (same space as AX)
    /// `kCGWindowNumber`: the `SCWindow.windowID` thumbnails are matched by.
    var windowNumber: UInt32? = nil
}

/// A window from an app's `kAXWindowsAttribute`.
struct AXWindowRecord: Equatable, Sendable {
    var pid: pid_t
    var appName: String
    var title: String
    var frame: CGRect?
    var isMinimized: Bool
}

/// One row of the switcher.
struct SwitcherRow: Identifiable, Equatable, Sendable {
    let id: Int
    var pid: pid_t
    var title: String
    var appName: String
    var isMinimized: Bool
    var isOnScreen: Bool
    /// AX frame, for the position glyph.
    var frame: CGRect? = nil
    /// Index into `NSScreen.screens` of the display the window is on.
    var screenIndex: Int? = nil
    /// CG window number, when the window was matched on screen (thumbnails).
    var windowNumber: UInt32? = nil
    /// The owning app's bundle path, for its icon.
    var bundlePath: String? = nil
    /// The owning app is hidden (⌘H), so its windows are off screen on this Space too.
    var isAppHidden: Bool = false
}

enum SwitcherOrdering {
    /// Orders AX windows for the switcher. Returns indices into `axWindows` and how many of the
    /// leading indices are windows matched on screen.
    ///
    /// On-screen windows come first in z-order: each CG window is matched to an unused AX window
    /// of the same process whose frame matches within `tolerance` (minimized windows never
    /// match). CG windows without an AX match are dropped, since qalm cannot act on them. The
    /// remaining AX windows (other Spaces, minimized, hidden apps) follow, grouped by app: apps
    /// seen on screen first, in z-order, then the others in `appOrder`, then anything left. Within
    /// a group the app's own AX order is kept.
    static func order(onScreen: [OnScreenWindow], axWindows: [AXWindowRecord], appOrder: [pid_t],
                      tolerance: CGFloat = 2) -> (indices: [Int], onScreenCount: Int) {
        let result = orderMatching(onScreen: onScreen, axWindows: axWindows, appOrder: appOrder, tolerance: tolerance)
        return (result.indices, result.onScreenCount)
    }

    /// `order` plus, for each matched AX index, the index of the CG window it matched.
    static func orderMatching(onScreen: [OnScreenWindow], axWindows: [AXWindowRecord], appOrder: [pid_t],
                              tolerance: CGFloat = 2) -> (indices: [Int], onScreenCount: Int, matches: [Int: Int]) {
        var used = Set<Int>()
        var result: [Int] = []
        var matches: [Int: Int] = [:]
        var appsSeen: [pid_t] = []
        for (cgIndex, cg) in onScreen.enumerated() {
            let match = axWindows.indices.first { i in
                let ax = axWindows[i]
                guard !used.contains(i), ax.pid == cg.pid, !ax.isMinimized, let frame = ax.frame else { return false }
                return SnapGeometry.matches(frame, cg.frame, tolerance: tolerance)
            }
            if let match {
                used.insert(match)
                result.append(match)
                matches[match] = cgIndex
                if !appsSeen.contains(cg.pid) { appsSeen.append(cg.pid) }
            }
        }
        let onScreenCount = result.count
        var groupOrder = appsSeen
        for pid in appOrder where !groupOrder.contains(pid) { groupOrder.append(pid) }
        for ax in axWindows where !groupOrder.contains(ax.pid) { groupOrder.append(ax.pid) }
        for pid in groupOrder {
            for i in axWindows.indices where !used.contains(i) && axWindows[i].pid == pid {
                used.insert(i)
                result.append(i)
            }
        }
        return (result, onScreenCount, matches)
    }
}

/// A titled run of rows in the switcher list.
struct SwitcherSection: Equatable, Sendable {
    var title: String
    var rows: [SwitcherRow]
}

enum SwitcherSections {
    static let thisSpace = "This Space"
    static let otherWindows = "Other windows"

    /// "This Space" (on-screen, z-order) then "Other windows" grouped by app in the order the
    /// apps first appear. Empty sections are left out. The concatenated rows are the display
    /// order, which is also the selection order.
    static func sections(_ rows: [SwitcherRow]) -> [SwitcherSection] {
        let here = rows.filter(\.isOnScreen)
        var apps: [pid_t] = []
        for row in rows where !row.isOnScreen && !apps.contains(row.pid) { apps.append(row.pid) }
        let others = apps.flatMap { pid in rows.filter { !$0.isOnScreen && $0.pid == pid } }
        var result: [SwitcherSection] = []
        if !here.isEmpty { result.append(SwitcherSection(title: thisSpace, rows: here)) }
        if !others.isEmpty { result.append(SwitcherSection(title: otherWindows, rows: others)) }
        return result
    }

    /// Rows in the order the sections draw them.
    static func displayOrder(_ rows: [SwitcherRow]) -> [SwitcherRow] { sections(rows).flatMap(\.rows) }

    /// VoiceOver text for the badges of a row.
    static func badgeLabels(_ row: SwitcherRow, displayName: String?) -> [String] {
        var labels: [String] = []
        if row.isMinimized { labels.append("Minimized") }
        if !row.isOnScreen && !row.isMinimized { labels.append(row.isAppHidden ? "Hidden" : "On another Space") }
        if let displayName { labels.append("On \(displayName)") }
        return labels
    }

    /// "9 windows".
    static func countText(_ count: Int) -> String { "\(count) \(count == 1 ? "window" : "windows")" }
}

/// Grid navigation (design spec 4.4): arrows move in two dimensions over tiles laid out
/// row-major in `columns` columns.
enum SwitcherGrid {
    static let columns = 4
    static let visibleRows = 2
    static let tileSize = CGSize(width: 216, height: 150)

    /// The index after moving `dx` columns and `dy` rows from `index`. Left and right wrap
    /// through the whole list; up and down stay in the same column and stop at the edges.
    static func move(from index: Int, dx: Int, dy: Int, count: Int, columns: Int = columns) -> Int {
        guard count > 0 else { return 0 }
        if dx != 0 { return ((index + dx) % count + count) % count }
        let target = index + dy * columns
        return target >= 0 && target < count ? target : index
    }
}

/// Selection and filter state of an open switcher. Pure value logic; the panel renders it.
struct SwitcherSession: Equatable, Sendable {
    private(set) var rows: [SwitcherRow]
    private(set) var filter = ""
    private(set) var visible: [SwitcherRow]
    private(set) var selectedIndex: Int

    /// The first forward press selects the second row (the previous window); the first backward
    /// press selects the last row.
    init(rows: [SwitcherRow], forward: Bool) {
        self.rows = rows
        self.visible = rows
        if rows.isEmpty {
            selectedIndex = 0
        } else if forward {
            selectedIndex = rows.count > 1 ? 1 : 0
        } else {
            selectedIndex = rows.count - 1
        }
    }

    var selected: SwitcherRow? { visible.indices.contains(selectedIndex) ? visible[selectedIndex] : nil }

    /// Moves the selection, wrapping around.
    mutating func move(by offset: Int) {
        guard !visible.isEmpty else { return }
        let n = visible.count
        selectedIndex = ((selectedIndex + offset) % n + n) % n
    }

    /// Grid arrows.
    mutating func moveInGrid(dx: Int, dy: Int, columns: Int = SwitcherGrid.columns) {
        selectedIndex = SwitcherGrid.move(from: selectedIndex, dx: dx, dy: dy, count: visible.count, columns: columns)
    }

    mutating func select(id: SwitcherRow.ID) {
        if let i = visible.firstIndex(where: { $0.id == id }) { selectedIndex = i }
    }

    /// Filters by title or app name (fuzzy subsequence, original order kept) and selects the
    /// first match.
    mutating func setFilter(_ text: String) {
        filter = text
        visible = Self.filtered(rows, text)
        selectedIndex = 0
    }

    /// Drops rows (a closed window, a hidden app); the selection stays at the same position, so
    /// it moves to the next row, clamped to the end.
    mutating func remove(where shouldRemove: (SwitcherRow) -> Bool) {
        rows.removeAll(where: shouldRemove)
        visible.removeAll(where: shouldRemove)
        selectedIndex = visible.isEmpty ? 0 : min(selectedIndex, visible.count - 1)
    }

    /// Changes one row in place (minimised state).
    mutating func update(id: SwitcherRow.ID, _ change: (inout SwitcherRow) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == id }) { change(&rows[i]) }
        if let i = visible.firstIndex(where: { $0.id == id }) { change(&visible[i]) }
    }

    private static func filtered(_ rows: [SwitcherRow], _ text: String) -> [SwitcherRow] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return rows }
        return rows.filter {
            FuzzyMatcher.score(query: query, candidate: $0.title) != nil
                || FuzzyMatcher.score(query: query, candidate: $0.appName) != nil
        }
    }
}

/// What the panel observes.
@MainActor @Observable final class SwitcherViewModel {
    var session: SwitcherSession?
    /// List or grid, while open.
    var style: SwitcherStyle = .list
    /// Grid is offered (Screen Recording granted and `windows.thumbnails` on).
    var gridAvailable = false
    init() {}
}
