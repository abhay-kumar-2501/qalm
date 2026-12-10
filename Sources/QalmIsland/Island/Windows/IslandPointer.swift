import Foundation
import QalmCore

/// Pointer handling of one Island (spec 6.2), with no global monitor: it hears only the
/// tracking area of its own panel (the visible shape; exactly the notch while closed) and clicks on it.
///
/// - Click toggles the bezel-expanded bar (`isBezel`): the details along the top edge. It closes
///   on a second click, a click in another app (the frontmost app changes), a Space change, Esc
///   (only when the Island's own panel receives it; never a global key monitor), or 3 s after
///   the pointer left it (as the card, #80).
/// - The drop-down card (`isExpanded`) opens only from the chevron at the end of that bar
///   (`openDetails()`). Where the bar cannot show (no notch, a hidden menu bar:
///   `clickOpensCard`), a click opens the card as before.
/// - Hover marks `isHovering` (the wings' small affordance). With "Open details on hover"
///   (`island.expandOn` = `hover`, the default), the pointer resting inside for `hoverDwell` after
///   it last moved enters the bar, never the card, so a pointer sliding along the top edge or
///   passing over the wings on its way to a menu does not. Intent needs real pointer movement:
///   the shape growing under a resting pointer (`entered(intent: false)`) never counts. Hover opens
///   nothing where the bar cannot show (`clickOpensCard`) or the controller says it may not
///   (`hoverMayOpen`: crowded menus or status items, a menu being tracked). A hover-opened bar closes
///   `collapseDelay` after the pointer has left it; a click pins it.
/// - A pinned card closes on a second click, when the frontmost app changes, on a Space change,
///   or 3 s after the pointer left.
/// - Running an action in it closes it.
/// - Nothing opens it by itself: events play the bar for a few seconds from the controller, never here.
///
/// Every delay is a one-shot from the injected scheduler; nothing repeats.
@MainActor final class IslandPointer {
    /// The drop-down card is open.
    private(set) var isExpanded = false
    /// The bezel-expanded bar is held open by the pointer (a click, or the hover dwell).
    private(set) var isBezel = false
    private(set) var isPinned = false
    /// The pointer is on the closed Island (the wings' hover affordance).
    private(set) var isHovering = false
    var expandOn: IslandExpandOn {
        didSet { if expandOn == .click { dwellToken = nil } }
    }
    /// The display cannot show the bezel bar (no notch, a hidden menu bar): a click (only) opens the
    /// card there; hover opens nothing. Set by the controller on every layout; a bar held
    /// open when it turns true is let go without `onChange` (the controller is laying out already).
    var clickOpensCard = false {
        didSet {
            guard clickOpensCard, isBezel else { return }
            isBezel = false
            isPinned = false
            collapseToken = nil
            syncHover()
        }
    }
    /// Where the bar cannot show only because the menus are unread, the hover dwell opens the card
    /// (unpinned, closing when the pointer leaves), as a click does. Set by the controller on every layout.
    var hoverOpensCard = false {
        didSet { if !hoverOpensCard, !(hoverMayOpen && !clickOpensCard) { dwellToken = nil } }
    }
    /// The hover dwell may open the bar on this display: set by the controller on every layout
    /// (false while the bar would be at its floor, the status items are unmeasured, or a menu is
    /// being tracked). A click still opens it.
    var hoverMayOpen = true {
        didSet { if !hoverMayOpen, !hoverOpensCard { dwellToken = nil } }
    }
    /// Called whenever `isExpanded` or `isBezel` changes, with `isExpanded`.
    var onChange: (@MainActor (Bool) -> Void)?
    /// Called whenever `isHovering` changes.
    var onHoverChange: (@MainActor (Bool) -> Void)?

    private let scheduler: any OneShotScheduling
    private var inside = false
    /// Where the pointer last counted as moving (`moved(to:)`); nil until the first point after an
    /// entry, a settle or an exit.
    private var lastMovePoint: CGPoint?
    /// The Island closed while the pointer was still on the shape: no hover dwell until it leaves,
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

    /// Open in any form (the bar or the card).
    var isOpen: Bool { isExpanded || isBezel }

    /// The pointer is inside the shape. `intent` is false when the shape grew under a pointer that
    /// did not move (a tracking-area update): that is never a hover intent.
    func entered(intent: Bool = true) {
        inside = true
        lastMovePoint = nil
        collapseToken = nil
        pinToken = nil
        syncHover()
        if intent { startDwell() }
    }

    /// How far (|dx| + |dy|, screen points) the pointer must get from where it last counted as
    /// moving before it counts again. Measured from an anchor, not per event, so jitter around a
    /// point never counts while a slow drift or slide still does once it adds up.
    nonisolated static let minimumMove: CGFloat = 2

    /// The pointer is at `screenPoint` (screen coordinates, so a panel resizing under a still
    /// pointer is no move). The first point after an entry, a settle or an exit only anchors;
    /// after that, reaching `minimumMove` from the anchor is a real move (`moved()`) and re-anchors.
    func moved(to screenPoint: CGPoint) {
        guard inside else { return }
        guard let anchor = lastMovePoint else {
            lastMovePoint = screenPoint
            return
        }
        guard abs(screenPoint.x - anchor.x) + abs(screenPoint.y - anchor.y) >= Self.minimumMove else { return }
        lastMovePoint = screenPoint
        moved()
    }

    /// A real move inside the shape (from `moved(to:)`): intent, even when it was already inside. The dwell
    /// restarts, so the bar opens once the pointer settles, not while it slides across.
    func moved() {
        guard inside else { return }
        dwellToken = nil
        startDwell()
    }

    private func startDwell() {
        guard !isOpen, expandOn == .hover, (hoverMayOpen && !clickOpensCard) || hoverOpensCard, dwellToken == nil,
              !suppressDwellUntilExit else { return }
        dwellToken = scheduler.schedule(after: IslandConstants.hoverDwell) { [weak self] in
            guard let self else { return }
            self.dwellToken = nil
            // Hover only ever enters the bar, never the card.
            guard self.inside, !self.isOpen else { return }
            if self.hoverMayOpen, !self.clickOpensCard {
                self.openBezel(pinned: false)
            } else if self.hoverOpensCard {
                self.expand(pinned: false)
            }
        }
    }

    func exited() {
        inside = false
        lastMovePoint = nil
        suppressDwellUntilExit = false
        dwellToken = nil
        syncHover()
        // A clicked (pinned) bar or card closes `pinTimeout` after the pointer left (#80); a
        // hovered one after the short grace.
        guard isOpen else { return }
        if isPinned {
            pinToken = scheduler.schedule(after: IslandConstants.pinTimeout) { [weak self] in
                self?.pinToken = nil
                self?.collapse()
            }
        } else {
            scheduleCollapse()
        }
    }

    private func scheduleCollapse() {
        collapseToken = scheduler.schedule(after: IslandConstants.collapseDelay) { [weak self] in
            guard let self else { return }
            self.collapseToken = nil
            if !self.inside { self.collapse() }
        }
    }

    func clicked() {
        dwellToken = nil
        if isExpanded {
            if isPinned { collapse() } else { expand(pinned: true) }
        } else if clickOpensCard {
            expand(pinned: true)
        } else if isBezel, isPinned {
            collapse()
        } else {
            openBezel(pinned: true)
        }
    }

    /// The chevron at the end of the bezel bar: the drop-down card.
    func openDetails() {
        dwellToken = nil
        expand(pinned: true)
    }

    /// Esc, delivered to the Island's own panel (never a global key monitor): whatever is open closes.
    func escape() {
        collapse()
    }

    /// `NSWorkspace.didActivateApplicationNotification`: a click in another app.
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
        lastMovePoint = nil
        suppressDwellUntilExit = false
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        let was = isOpen
        isExpanded = false
        isBezel = false
        isPinned = false
        syncHover()
        if was { onChange?(false) }
    }

    private func openBezel(pinned: Bool) {
        collapseToken = nil
        pinToken = nil
        isPinned = pinned
        guard !isBezel else { return }
        isBezel = true
        syncHover()
        onChange?(isExpanded)
    }

    private func expand(pinned: Bool) {
        collapseToken = nil
        pinToken = nil
        isPinned = pinned
        guard !isExpanded else { return }
        isExpanded = true
        isBezel = false
        syncHover()
        onChange?(true)
    }

    private func collapse() {
        dwellToken = nil
        collapseToken = nil
        pinToken = nil
        isPinned = false
        guard isOpen else { return }
        if inside { suppressDwellUntilExit = true }
        isExpanded = false
        isBezel = false
        syncHover()
        onChange?(false)
    }

    private func syncHover() {
        let hovering = inside && !isOpen
        guard hovering != isHovering else { return }
        isHovering = hovering
        onHoverChange?(hovering)
    }
}
