import Foundation
import QalmCore

/// Pointer handling of one Island (spec 6.2), with no global monitor: it hears only the
/// tracking areas of its own core (or pill) and tray windows, and clicks on the core.
///
/// - Hover: 150 ms inside the core expands (when `island.expandOn` is `hover`).
/// - Collapse: 400 ms after the pointer has left both the core and the tray.
/// - A click on the core pins the tray; a pinned tray closes on a second click, when the
///   frontmost app changes, or after 20 s without the pointer inside.
/// - A notice may open the tray by itself; it closes again when the notice's transient ends,
///   unless the pointer went in.
///
/// Every delay is a one-shot from the injected scheduler; nothing repeats.
@MainActor final class IslandPointer {
    enum Region: Hashable { case core, tray }

    private(set) var isExpanded = false
    private(set) var isPinned = false
    private(set) var isAutoOpened = false
    var expandOn: IslandExpandOn {
        didSet { if expandOn == .click { dwellToken = nil } }
    }
    /// Called whenever `isExpanded` changes.
    var onChange: (@MainActor (Bool) -> Void)?

    private let scheduler: any OneShotScheduling
    private var inside: Set<Region> = []
    private var dwellToken: ObservationToken?
    private var collapseToken: ObservationToken?
    private var pinToken: ObservationToken?

    init(scheduler: any OneShotScheduling, expandOn: IslandExpandOn) {
        self.scheduler = scheduler
        self.expandOn = expandOn
    }

    /// One-shots pending (diagnostics and tests).
    var pendingOneShots: Int { [dwellToken, collapseToken, pinToken].compactMap { $0 }.count }

    func entered(_ region: Region) {
        inside.insert(region)
        collapseToken = nil
        pinToken = nil
        if region == .tray { isAutoOpened = false }
        if region == .core, !isExpanded, expandOn == .hover, dwellToken == nil {
            dwellToken = scheduler.schedule(after: IslandConstants.hoverDwell) { [weak self] in
                guard let self else { return }
                self.dwellToken = nil
                if self.inside.contains(.core), !self.isExpanded { self.expand(pinned: false, auto: false) }
            }
        }
    }

    func exited(_ region: Region) {
        inside.remove(region)
        if region == .core { dwellToken = nil }
        guard inside.isEmpty, isExpanded else { return }
        if isPinned {
            pinToken = scheduler.schedule(after: IslandConstants.pinTimeout) { [weak self] in
                self?.pinToken = nil
                self?.collapse()
            }
        } else if !isAutoOpened {
            collapseToken = scheduler.schedule(after: IslandConstants.collapseDelay) { [weak self] in
                guard let self else { return }
                self.collapseToken = nil
                if self.inside.isEmpty { self.collapse() }
            }
        }
    }

    func clickedCore() {
        dwellToken = nil
        if isExpanded, isPinned {
            collapse()
        } else {
            expand(pinned: true, auto: false)
        }
    }

    /// `NSWorkspace.didActivateApplicationNotification`.
    func appActivated() {
        if isPinned { collapse() }
    }

    /// A notice opened the tray by itself.
    func autoOpen() {
        guard !isExpanded else { return }
        expand(pinned: false, auto: true)
    }

    /// The notice that opened the tray is no longer shown.
    func autoOpenEnded() {
        guard isAutoOpened, !isPinned, inside.isEmpty else { return }
        collapse()
    }

    /// Collapses and cancels every one-shot (lock, rebuild, Island off).
    func reset() {
        inside.removeAll()
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        let was = isExpanded
        isExpanded = false
        isPinned = false
        isAutoOpened = false
        if was { onChange?(false) }
    }

    private func expand(pinned: Bool, auto: Bool) {
        collapseToken = nil
        pinToken = nil
        isPinned = pinned
        isAutoOpened = auto
        guard !isExpanded else { return }
        isExpanded = true
        onChange?(true)
    }

    private func collapse() {
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        isPinned = false
        isAutoOpened = false
        guard isExpanded else { return }
        isExpanded = false
        onChange?(false)
    }
}
