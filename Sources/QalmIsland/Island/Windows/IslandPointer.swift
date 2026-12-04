import Foundation
import QalmCore

/// Pointer handling of one Island (spec 6.2), with no global monitor: it hears only the
/// tracking area of its own panel (the visible shape; exactly the notch while closed) and clicks on it.
///
/// - Hover: 250 ms of intent inside the Island opens it (when `island.expandOn` is `hover`), so a
///   pointer passing over the wings on its way to a menu does not open it.
/// - Collapse: 350 ms after the pointer has left it.
/// - A click pins it open; a pinned Island closes on a second click, when the frontmost app
///   changes (the next click in another app), on a Space change, or 3 s after the pointer left.
/// - Running an action in it closes it.
/// - A notice may open it by itself; it closes again when the notice's transient ends, unless the
///   pointer went in.
///
/// Every delay is a one-shot from the injected scheduler; nothing repeats.
@MainActor final class IslandPointer {
    private(set) var isExpanded = false
    private(set) var isPinned = false
    private(set) var isAutoOpened = false
    var expandOn: IslandExpandOn {
        didSet { if expandOn == .click { dwellToken = nil } }
    }
    /// Called whenever `isExpanded` changes.
    var onChange: (@MainActor (Bool) -> Void)?

    private let scheduler: any OneShotScheduling
    private var inside = false
    private var dwellToken: ObservationToken?
    private var collapseToken: ObservationToken?
    private var pinToken: ObservationToken?

    init(scheduler: any OneShotScheduling, expandOn: IslandExpandOn) {
        self.scheduler = scheduler
        self.expandOn = expandOn
    }

    /// One-shots pending (diagnostics and tests).
    var pendingOneShots: Int { [dwellToken, collapseToken, pinToken].compactMap { $0 }.count }

    func entered() {
        inside = true
        collapseToken = nil
        pinToken = nil
        if isExpanded { isAutoOpened = false }
        if !isExpanded, expandOn == .hover, dwellToken == nil {
            dwellToken = scheduler.schedule(after: IslandConstants.hoverDwell) { [weak self] in
                guard let self else { return }
                self.dwellToken = nil
                if self.inside, !self.isExpanded { self.expand(pinned: false, auto: false) }
            }
        }
    }

    func exited() {
        inside = false
        dwellToken = nil
        guard isExpanded else { return }
        if isPinned {
            pinToken = scheduler.schedule(after: IslandConstants.pinTimeout) { [weak self] in
                self?.pinToken = nil
                self?.collapse()
            }
        } else if !isAutoOpened {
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
            expand(pinned: true, auto: false)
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

    /// A notice opened the tray by itself.
    func autoOpen() {
        guard !isExpanded else { return }
        expand(pinned: false, auto: true)
    }

    /// The notice that opened the tray is no longer shown.
    func autoOpenEnded() {
        guard isAutoOpened, !isPinned, !inside else { return }
        collapse()
    }

    /// Collapses and cancels every one-shot (lock, rebuild, Island off).
    func reset() {
        inside = false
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
