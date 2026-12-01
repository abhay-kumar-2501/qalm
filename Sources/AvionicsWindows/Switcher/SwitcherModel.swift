import CoreGraphics
import Foundation
import AvionicsCore
import Observation

/// A window as `CGWindowListCopyWindowInfo` reports it: layer 0, in front-to-back order.
/// Only process ID and bounds are read; window titles are not, so no Screen Recording is needed.
struct OnScreenWindow: Equatable, Sendable {
    var pid: pid_t
    var frame: CGRect          // CG global coordinates (same space as AX)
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
}

enum SwitcherOrdering {
    /// Orders AX windows for the switcher. Returns indices into `axWindows` and how many of the
    /// leading indices are windows matched on screen.
    ///
    /// On-screen windows come first in z-order: each CG window is matched to an unused AX window
    /// of the same process whose frame matches within `tolerance` (minimized windows never
    /// match). CG windows without an AX match are dropped, since Avionics cannot act on them. The
    /// remaining AX windows (other Spaces, minimized, hidden apps) follow, grouped by app: apps
    /// seen on screen first, in z-order, then the others in `appOrder`, then anything left. Within
    /// a group the app's own AX order is kept.
    static func order(onScreen: [OnScreenWindow], axWindows: [AXWindowRecord], appOrder: [pid_t],
                      tolerance: CGFloat = 2) -> (indices: [Int], onScreenCount: Int) {
        var used = Set<Int>()
        var result: [Int] = []
        var appsSeen: [pid_t] = []
        for cg in onScreen {
            let match = axWindows.indices.first { i in
                let ax = axWindows[i]
                guard !used.contains(i), ax.pid == cg.pid, !ax.isMinimized, let frame = ax.frame else { return false }
                return SnapGeometry.matches(frame, cg.frame, tolerance: tolerance)
            }
            if let match {
                used.insert(match)
                result.append(match)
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
        return (result, onScreenCount)
    }
}

/// Selection and filter state of an open switcher. Pure value logic; the panel renders it.
struct SwitcherSession: Equatable, Sendable {
    let rows: [SwitcherRow]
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

    mutating func select(id: SwitcherRow.ID) {
        if let i = visible.firstIndex(where: { $0.id == id }) { selectedIndex = i }
    }

    /// Filters by title or app name (fuzzy subsequence, original order kept) and selects the
    /// first match.
    mutating func setFilter(_ text: String) {
        filter = text
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            visible = rows
        } else {
            visible = rows.filter {
                FuzzyMatcher.score(query: query, candidate: $0.title) != nil
                    || FuzzyMatcher.score(query: query, candidate: $0.appName) != nil
            }
        }
        selectedIndex = 0
    }
}

/// What the panel observes.
@MainActor @Observable final class SwitcherViewModel {
    var session: SwitcherSession?
    init() {}
}
