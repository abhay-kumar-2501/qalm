import AppKit
import Observation
import QuartzCore
import QalmCore
import SwiftUI

/// What a display's Island should look like right now.
struct IslandSurfaceState: Equatable {
    /// False while locked, asleep, hidden for a full-screen app, or with no Island on this display:
    /// the panel is ordered out at once.
    var visible: Bool
    /// The mode the shape morphs to.
    var mode: IslandMode
    /// False when the shape has nothing to show and the panel leaves after it fades (the idle
    /// pill on a display without a notch). Always true on a notched display: closed is the notch.
    var shown: Bool
    /// `island.hideWhileSharing`: `sharingType = .none`.
    var hideWhileSharing: Bool
    /// The display's geometry the state was laid out for. Part of the state so an in-place
    /// change (the Dock or an auto-hidden bar moving the band, a new pill position) is applied
    /// even when the mode is the same (N3).
    var geometry: IslandGeometry
    /// False for the first state after unlock or wake: the shape and its content are put back as
    /// they were, without the morph or the entrance (an unchanged state never replays).
    var animated = true
}

/// Pointer events from one display's panel.
struct IslandSurfaceEvents {
    /// The pointer moved into the shape.
    var entered: @MainActor () -> Void
    var exited: @MainActor () -> Void
    var clicked: @MainActor () -> Void
    /// The shape grew (or moved) under a pointer that did not move: inside, but no hover intent.
    var settledInside: @MainActor () -> Void = {}
    /// The pointer moved while inside the shape, to this screen point.
    var moved: @MainActor (CGPoint) -> Void = { _ in }
    /// The chevron at the end of the bezel bar: open the drop-down card.
    var openDetails: @MainActor () -> Void = {}
    /// Esc reached the Island's own panel (never a global key monitor).
    var escape: @MainActor () -> Void = {}
}

/// One display's Island panel. The live one is `IslandWindowSurface`; tests use a fake.
@MainActor protocol IslandSurface: AnyObject {
    func apply(_ state: IslandSurfaceState)
    func tearDown()
    /// Island windows of this surface currently on screen (Diagnostics).
    var windowsOnScreen: Int { get }
}

@MainActor protocol IslandSurfaceMaking: AnyObject {
    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface
}

// MARK: - Presented state

/// What the panel's SwiftUI content draws: the mode and shape it has been told to show, set with
/// the animation that morphs to it. Only the panel writes it, so a panel resize and the start of a
/// morph never land in the same transaction.
@MainActor @Observable final class IslandStage {
    private(set) var mode: IslandMode
    private(set) var shape: IslandShapeSpec
    private(set) var shown: Bool
    /// Bumped on every present; keys the cross-fade under Reduce Motion.
    private(set) var revision = 0
    /// The last present morphed with an animation: the content plays its entrance. False when the
    /// state was put back without one (unlock, wake), so nothing replays.
    private(set) var animatesContent = true
    /// The panel's center less the notch's center, set (without animation) whenever the panel
    /// moves, so a shape with unequal wings stays put on screen while the panel resizes.
    private(set) var panelOffset: CGFloat = 0
    @ObservationIgnored var onTap: (@MainActor () -> Void)?
    /// The bezel bar's chevron.
    @ObservationIgnored var onOpenDetails: (@MainActor () -> Void)?

    init(mode: IslandMode, shape: IslandShapeSpec, shown: Bool) {
        self.mode = mode
        self.shape = shape
        self.shown = shown
    }

    /// The motion for a change from `old` to `new` (the shared `IslandMotion` spring; Reduce
    /// Motion: a plain cross-fade).
    static func animation(from old: IslandMode, to new: IslandMode, reduceMotion: Bool) -> Animation {
        IslandMotion.shape(from: old, to: new, reduceMotion: reduceMotion)
    }

    func setPanelOffset(_ offset: CGFloat) {
        guard offset != panelOffset else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { panelOffset = offset }
    }

    func present(mode: IslandMode, shape: IslandShapeSpec, shown: Bool, animation: Animation?) {
        guard mode != self.mode || shape != self.shape || shown != self.shown else { return }
        let apply = {
            self.mode = mode
            self.shape = shape
            self.shown = shown
            self.revision += 1
            self.animatesContent = animation != nil
        }
        if let animation { withAnimation(animation, apply) } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, apply)
        }
    }
}

// MARK: - Live window

/// The one borderless, non-activating panel per display: level `.statusBar + 1`, never key or
/// main, never activates qalm, on every Space and beside full-screen apps (spec 6.2, 6.3).
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // no Island shape casts a shadow
        // `ignoresMouseEvents` is left at its default, never set: a non-opaque window then lets
        // clicks through where nothing is drawn (the band beside the expanded shape's neck), and
        // the root view's hit test returns nothing there too (B6).
        isReleasedWhenClosed = false
        animationBehavior = .none
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Ordering in or out has no notification of its own: the music bars re-check visibility on it.
    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        postOrdering()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        postOrdering()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        postOrdering()
    }

    private func postOrdering() { NotificationCenter.default.post(name: .islandPanelDidChangeOrdering, object: self) }
}

/// The panel's content view: hover through one tracking area (no global monitor) that covers the
/// shape being shown, not the whole panel (which may still be the larger frame of a shape that
/// is closing, or hold the expanded shape's shadow), and a SwiftUI host whose controls work on
/// the first click without activating qalm.
final class IslandRootView: NSView {
    var onEnter: (@MainActor () -> Void)?
    var onExit: (@MainActor () -> Void)?
    /// Inside without the pointer moving (the shape grew under it): not a hover intent.
    var onSettleInside: (@MainActor () -> Void)?
    /// The pointer moved inside the shape: its screen point (the pointer judges real movement).
    var onMove: (@MainActor (CGPoint) -> Void)?
    /// Esc, when this panel receives it (`cancelOperation`); there is no global key monitor.
    var onEscape: (@MainActor () -> Void)?
    private var areas: [NSTrackingArea] = []
    private var pointerInside = false

    /// The size of the shape the panel shows, laid out from its top center (as SwiftUI draws it).
    var shapeSize: CGSize = .zero {
        didSet { if shapeSize != oldValue { updateTrackingAreas() } }
    }
    /// How far the shape sits right of the panel's center (unequal wings).
    var shapeOffset: CGFloat = 0 {
        didSet { if shapeOffset != oldValue { updateTrackingAreas() } }
    }
    /// The expanded shape's part inside the menu bar band (B6), in the shape's coordinates (origin
    /// top-left): only it and the body below the band track the pointer and take clicks, so the
    /// band beside it is outside the Island.
    var neck: CGRect? {
        didSet { if neck != oldValue { updateTrackingAreas() } }
    }

    /// The shape's rectangle in this view's coordinates (origin bottom-left).
    var shapeRect: CGRect {
        CGRect(x: ((bounds.width - shapeSize.width) / 2).rounded() + shapeOffset, y: bounds.height - shapeSize.height,
               width: shapeSize.width, height: shapeSize.height)
    }

    /// The rectangles the shape covers: the whole one, or the neck and the body under it.
    var trackedRects: [CGRect] {
        let rect = shapeRect
        guard rect.width > 0, rect.height > 0 else { return [] }
        guard let neck, neck.height < rect.height else { return [rect] }
        let neckRect = CGRect(x: rect.minX + neck.minX, y: rect.maxY - neck.height, width: neck.width, height: neck.height)
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - neck.height)
        return [neckRect, body]
    }

    /// Clicks on the shape go to its controls. Anywhere else (the band beside the neck, a panel
    /// still at a larger frame while a shape shrinks) is not the Island's: nil, and nothing is
    /// drawn there, so the click passes through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        if trackedRects.contains(where: { $0.contains(local) }) { return super.hitTest(point) }
        return nil
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() } else { super.cancelOperation(sender) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for old in areas { removeTrackingArea(old) }
        areas = trackedRects.map { rect in
            NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self, userInfo: nil)
        }
        for new in areas { addTrackingArea(new) }
        guard !areas.isEmpty else {
            setInside(false, intent: true)
            return
        }
        // A new area sends no event for where the pointer already is: settle it from the
        // pointer's position in this window (our own window; no global monitor).
        // A shape growing under a resting pointer is not the pointer moving in (no hover intent).
        if let window { settle(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), intent: false) }
    }

    /// Inside when the point is in any tracked rectangle (moving from the neck to the body is
    /// not an exit).
    private func settle(at point: CGPoint, intent: Bool) {
        setInside(trackedRects.contains { $0.contains(point) }, intent: intent)
    }

    private func setInside(_ inside: Bool, intent: Bool) {
        // Already inside (settled or entered): a repeated enter, such as the one AppKit sends after
        // the tracking areas swap under a resting pointer, is nothing. Real movement arrives
        // through `mouseMoved` and the pointer's 2 pt anchor.
        guard inside != pointerInside else { return }
        pointerInside = inside
        if !inside { onExit?() } else if intent { onEnter?() } else { onSettleInside?() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { setInside(true, intent: true) }
    override func mouseExited(with event: NSEvent) { settle(at: convert(event.locationInWindow, from: nil), intent: true) }
    override func mouseMoved(with event: NSEvent) {
        // Screen coordinates: the panel's frame moves as the shape resizes, the screen does not.
        guard pointerInside else { return }
        onMove?(event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }
}

/// A hosting view whose buttons work on the first click in a non-activating panel, and which never
/// sizes its window (the surface owns the frame).
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One display's Island: a single panel whose frame is the visible shape's bounding box. The shape
/// itself animates in SwiftUI; the panel is never resized while it animates. When the shape grows,
/// the panel takes the larger frame first and the morph starts on the next runloop turn; when it
/// shrinks, the morph runs inside the old frame and the panel takes the smaller one once it has
/// settled. The shape is laid out from the top center, and every frame is centered on the notch with
/// its top on the top of the screen, so a resize never moves what is drawn.
@MainActor final class IslandWindowSurface: IslandSurface {
    private let display: IslandDisplayModel
    private let panel = IslandPanel()
    private let stage: IslandStage
    private let root = IslandRootView()
    private let hud: HUDEnvironment
    private var last: IslandSurfaceState?
    private var generation = 0
    private var pendingShrink: DispatchWorkItem?

    init(display: IslandDisplayModel, hud: HUDEnvironment, events: IslandSurfaceEvents) {
        self.display = display
        self.hud = hud
        let geometry = display.geometry
        stage = IslandStage(mode: .closed, shape: geometry.shape(for: .closed), shown: !geometry.usesPill)
        stage.onTap = { events.clicked() }
        stage.onOpenDetails = { events.openDetails() }
        let root = self.root
        root.onEnter = { events.entered() }
        root.onExit = { events.exited() }
        root.onSettleInside = { events.settledInside() }
        root.onMove = { events.moved($0) }
        root.onEscape = { events.escape() }
        let host = IslandHostingView(rootView: IslandView(display: display, stage: stage).islandEnvironment(hud))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            host.topAnchor.constraint(equalTo: root.topAnchor),
            host.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        panel.contentView = root
    }

    private var reduceMotion: Bool { hud.rendering.accessibility.reduceMotion }

    func apply(_ state: IslandSurfaceState) {
        panel.sharingType = state.hideWhileSharing ? .none : .readOnly
        guard state != last else { return }
        let previous = last
        last = state
        generation += 1
        pendingShrink?.cancel()
        pendingShrink = nil
        let geometry = state.geometry
        let shape = geometry.shape(for: state.mode)

        guard state.visible else {
            panel.orderOut(nil)
            present(mode: state.mode, shape: shape, shown: state.shown, animation: nil)
            return
        }
        let animation = state.animated ? IslandStage.animation(from: stage.mode, to: state.mode, reduceMotion: reduceMotion)
            : nil
        guard state.shown else {
            // Fade away, then leave (the idle pill).
            present(mode: state.mode, shape: shape, shown: false, animation: panel.isVisible ? animation : nil)
            schedule(after: IslandConstants.shrinkSettle) { [weak self] in self?.panel.orderOut(nil) }
            return
        }
        let target = geometry.panelFrame(for: state.mode)
        if !panel.isVisible || previous?.visible == false, !state.animated {
            // Back after unlock or wake: the shape as it is, at once.
            place(target)
            present(mode: state.mode, shape: shape, shown: true, animation: nil)
            panel.orderFrontRegardless()
            return
        }
        if !panel.isVisible || previous?.visible == false {
            // Appear: place the panel, show the current shape, then morph on the next turn.
            let appearing = !panel.isVisible && geometry.usesPill
            present(mode: appearing ? .closed : stage.mode, shape: stage.shape, shown: !appearing, animation: nil)
            place(target)
            panel.orderFrontRegardless()
            nextTurn { [weak self] in
                self?.present(mode: state.mode, shape: shape, shown: true, animation: animation)
            }
            return
        }
        let current = panel.frame
        if current.contains(target) {
            present(mode: state.mode, shape: shape, shown: true, animation: animation)
            if target != current {
                schedule(after: IslandConstants.shrinkSettle) { [weak self] in self?.place(target) }
            }
        } else {
            let grown = current.union(target)
            place(grown)
            nextTurn { [weak self] in
                self?.present(mode: state.mode, shape: shape, shown: true, animation: animation)
            }
            if grown != target {
                schedule(after: IslandConstants.shrinkSettle) { [weak self] in self?.place(target) }
            }
        }
    }

    /// Shows `mode` and moves the hover area onto that shape (nothing while hidden).
    private func present(mode: IslandMode, shape: IslandShapeSpec, shown: Bool, animation: Animation?) {
        stage.present(mode: mode, shape: shape, shown: shown, animation: animation)
        root.shapeSize = shown && last?.visible != false ? shape.size : .zero
        root.neck = shape.neck
        root.shapeOffset = shape.centerOffset - stage.panelOffset
    }

    /// Moves the panel. The shape's offset inside it changes first and in the same transaction
    /// (implicit animations off), so a shape with unequal wings never jumps sideways for a frame.
    private func place(_ frame: CGRect) {
        let notchMidX = display.geometry.notch?.midX ?? frame.midX
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.setPanelOffset(frame.midX - notchMidX)
        root.shapeOffset = stage.shape.centerOffset - stage.panelOffset
        root.layoutSubtreeIfNeeded()
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        CATransaction.commit()
    }

    /// Runs `body` on the next runloop turn unless another state arrived first.
    private func nextTurn(_ body: @escaping @MainActor () -> Void) {
        let generation = self.generation
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                body()
            }
        }
    }

    private func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) {
        let generation = self.generation
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                body()
            }
        }
        pendingShrink = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func tearDown() {
        generation += 1
        pendingShrink?.cancel()
        pendingShrink = nil
        stage.onTap = nil
        stage.onOpenDetails = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    var windowsOnScreen: Int { panel.isVisible ? 1 : 0 }

    /// The panel's frame while on screen, for Diagnostics.
    var frame: CGRect? { panel.isVisible ? panel.frame : nil }
}

@MainActor final class IslandWindowSurfaceFactory: IslandSurfaceMaking {
    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface {
        IslandWindowSurface(display: display, hud: rendering, events: events)
    }
}
