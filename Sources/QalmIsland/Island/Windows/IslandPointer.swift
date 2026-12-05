import Foundation
import QalmCore

/// Pointer handling of one Island (spec 6.2), with no global monitor: it hears only the
/// tracking area of its own panel (the visible shape; exactly the notch while closed) and clicks on it.
///
/// - Click opens it (the default). Hover only marks `isHovering` (the wings' small affordance).
/// - With "Open details on hover" (`island.expandOn` = `hover`), 250 ms of intent inside opens it,
///   so a pointer passing over the wings on its way to a menu does not. Intent needs real pointer
///   movement: the shape growing under a resting pointer (`entered(intent: false)`) never counts.
/// - Collapse: 350 ms after the pointer has left it.
/// - A click pins it open; a pinned Island closes on a second click, when the frontmost app
///   changes (the next click in another app), on a Space change, or 3 s after the pointer left.
/// - Running an action in it closes it.
/// - Nothing opens it by itself: no activity, notice or event (they only play the wings).
///
/// Every delay is a one-shot from the injected scheduler; nothing repeats.
@MainActor final class IslandPointer {
    private(set) var isExpanded = false
    private(set) var isPinned = false
    /// The pointer is on the closed Island (the wings' hover affordance).
    private(set) var isHovering = false
    var expandOn: IslandExpandOn {
        didSet { if expandOn == .click { dwellToken = nil } }
    }
    /// Called whenever `isExpanded` changes.
    var onChange: (@MainActor (Bool) -> Void)?
    /// Called whenever `isHovering` changes.
    var onHoverChange: (@MainActor (Bool) -> Void)?

    private let scheduler: any OneShotScheduling
    private var inside = false
    /// The card closed while the pointer was still on the shape: no hover dwell until it leaves,
    /// so "Open details on hover" never reopens what the user just closed.
    private var suppressDwellUntilExit = false
    private var dwellToken: ObservationToken?
    private var collapseToken: ObservationToken?
    private var pinToken: ObservationToken?

    init(scheduler: any OneShotScheduling, expandOn: IslandExpandOn) {
        self.scheduler = scheduler
        self.expandOn = expandOn
    }

    /// One-shots pending (diagnostics and tests).
    var pendingOneShots: Int { [dwellToken, collapseToken, pinToken].compactMap { $0 }.count }

    /// The pointer is inside the shape. `intent` is false when the shape grew under a pointer that
    /// did not move (a tracking-area update): that is never a hover intent.
    func entered(intent: Bool = true) {
        inside = true
        collapseToken = nil
        pinToken = nil
        syncHover()
        if intent { startDwell() }
    }

    /// The pointer moved inside the shape: real intent, even when it was already inside.
    func moved() {
        guard inside else { return }
        startDwell()
    }

    private func startDwell() {
        guard !isExpanded, expandOn == .hover, dwellToken == nil, !suppressDwellUntilExit else { return }
        dwellToken = scheduler.schedule(after: IslandConstants.hoverDwell) { [weak self] in
            guard let self else { return }
            self.dwellToken = nil
            if self.inside, !self.isExpanded { self.expand(pinned: false) }
        }
    }

    func exited() {
        inside = false
        suppressDwellUntilExit = false
        dwellToken = nil
        syncHover()
        guard isExpanded else { return }
        if isPinned {
            pinToken = scheduler.schedule(after: IslandConstants.pinTimeout) { [weak self] in
                self?.pinToken = nil
                self?.collapse()
            }
        } else {
            collapseToken = scheduler.schedule(after: IslandConstants.collapseDelay) { [weak self] in
                guard let self else { return }
                self.collapseToken = nil
                if !self.inside { self.collapse() }
            }
        }
    }

    func clicked() {
        dwellToken = nil
        if isExpanded, isPinned {
            collapse()
        } else {
            expand(pinned: true)
        }
    }

    /// `NSWorkspace.didActivateApplicationNotification`.
    func appActivated() {
        if isPinned { collapse() }
    }

    /// `NSWorkspace.activeSpaceDidChangeNotification`: whatever opened it, the Island closes.
    func spaceChanged() {
        collapse()
    }

    /// An action in the expanded Island ran: close it (B9).
    func actionRan() {
        collapse()
    }

    /// Collapses and cancels every one-shot (lock, rebuild, Island off).
    func reset() {
        inside = false
        suppressDwellUntilExit = false
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        let was = isExpanded
        isExpanded = false
        isPinned = false
        syncHover()
        if was { onChange?(false) }
    }

    private func expand(pinned: Bool) {
        collapseToken = nil
        pinToken = nil
        isPinned = pinned
        guard !isExpanded else { return }
        isExpanded = true
        syncHover()
        onChange?(true)
    }

    private func collapse() {
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        isPinned = false
        guard isExpanded else { return }
        if inside { suppressDwellUntilExit = true }
        isExpanded = false
        syncHover()
        onChange?(false)
    }

    private func syncHover() {
        let hovering = inside && !isExpanded
        guard hovering != isHovering else { return }
        isHovering = hovering
        onHoverChange?(hovering)
    }
}
