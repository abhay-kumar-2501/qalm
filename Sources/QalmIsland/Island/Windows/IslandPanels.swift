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

/// What the panel's SwiftUI content draws: the mode and shape it has been told to show. The shape
/// itself is drawn and morphed by `IslandMorphDriver` (Core Animation); the content here is laid
/// out at its final place and revealed through the morph's mask.
@MainActor @Observable final class IslandStage {
    private(set) var mode: IslandMode
    private(set) var shape: IslandShapeSpec
    private(set) var shown: Bool
    /// The last present was animated: the content plays its entrance. False when the state was put
    /// back without one (unlock, wake), so nothing replays.
    private(set) var animatesContent = true
    @ObservationIgnored var onTap: (@MainActor () -> Void)?
    /// The bezel bar's chevron.
    @ObservationIgnored var onOpenDetails: (@MainActor () -> Void)?

    init(mode: IslandMode, shape: IslandShapeSpec, shown: Bool) {
        self.mode = mode
        self.shape = shape
        self.shown = shown
    }

    /// What moves in place inside the content when the stage changes (the content's own
    /// entrances and exits carry their timing): the shared spring, or a cross-fade under Reduce Motion.
    static func contentAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: IslandMotion.crossFade) : IslandMotion.spring
    }

    func present(mode: IslandMode, shape: IslandShapeSpec, shown: Bool, animated: Bool, reduceMotion: Bool) {
        guard mode != self.mode || shape != self.shape || shown != self.shown || animated != animatesContent else { return }
        let apply = {
            self.mode = mode
            self.shape = shape
            self.shown = shown
            self.animatesContent = animated
        }
        if animated { withAnimation(Self.contentAnimation(reduceMotion: reduceMotion), apply) } else {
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
    /// The expanded shape's part inside the menu bar band (B6), in the shape's coordinates (origin
    /// top-left): only it and the body below the band track the pointer and take clicks, so the
    /// band beside it is outside the Island.
    var neck: CGRect? {
        didSet { if neck != oldValue { updateTrackingAreas() } }
    }
    /// The menu bar band's height from the top (0: none). With a neck, the body takes the pointer
    /// only below it: when the band is taller than the notch (and so than the neck), the sliver of
    /// the body inside the band never takes a click meant for the menu bar (B6).
    var band: CGFloat = 0 {
        didSet { if band != oldValue { updateTrackingAreas() } }
    }

    /// The shape's rectangle in this view's coordinates (origin bottom-left).
    var shapeRect: CGRect {
        CGRect(x: ((bounds.width - shapeSize.width) / 2).rounded(), y: bounds.height - shapeSize.height,
               width: shapeSize.width, height: shapeSize.height)
    }

    /// The rectangles the shape covers: the whole one, or the neck and the body under it.
    var trackedRects: [CGRect] {
        let rect = shapeRect
        guard rect.width > 0, rect.height > 0 else { return [] }
        guard let neck, neck.height < rect.height else { return [rect] }
        // The neck's column reaches the band's bottom; the body starts there (B6, see `band`).
        let top = min(rect.height, max(neck.height, band))
        let neckRect = CGRect(x: rect.minX + neck.minX, y: rect.maxY - top, width: neck.width, height: top)
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - top)
        return [neckRect, body].filter { !$0.isEmpty }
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

/// A plain layer-backed view for the morph's layers (the fill; the content's mask).
final class IslandLayerView: NSView {
    init(sublayer: CALayer? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        if let sublayer { layer?.addSublayer(sublayer) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// One display's Island: a single panel whose frame, at rest, is the visible shape's bounding box
/// (C13). The shape is Core Animation layers morphed by `IslandMorphDriver`, which grows the panel
/// before a morph that needs the room and shrinks it once the morph has settled; the SwiftUI
/// content sits above the fill, masked by the same morph. Every frame is centered on the notch with
/// its top on the top of the screen, so a resize never moves what is drawn.
@MainActor final class IslandWindowSurface: IslandSurface {
    private let display: IslandDisplayModel
    private let panel = IslandPanel()
    private let stage: IslandStage
    private let root = IslandRootView()
    private let driver: IslandMorphDriver
    private let hud: HUDEnvironment
    private var last: IslandSurfaceState?

    init(display: IslandDisplayModel, hud: HUDEnvironment, events: IslandSurfaceEvents, scheduler: any OneShotScheduling) {
        self.display = display
        self.hud = hud
        driver = IslandMorphDriver(scheduler: scheduler)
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
        root.wantsLayer = true
        // The fill under the content; the content clipped to the same morph (less the notch).
        let fill = IslandLayerView(sublayer: driver.layers.fillRoot)
        let clip = IslandLayerView()
        clip.layer?.mask = driver.layers.maskRoot
        let host = IslandHostingView(rootView: IslandView(display: display, stage: stage, drawsShape: false).islandEnvironment(hud))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            host.topAnchor.constraint(equalTo: clip.topAnchor),
            host.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
        ])
        root.addSubview(fill)
        root.addSubview(clip)
        panel.contentView = root
        fill.frame = root.bounds
        clip.frame = root.bounds
        let panel = self.panel
        driver.placePanel = { frame in
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        }
        driver.jump(to: Self.target(geometry, mode: .closed, shown: stage.shown), geometry: geometry,
                    opacity: stage.shown ? 1 : 0)
    }

    private var reduceMotion: Bool { hud.rendering.accessibility.reduceMotion }

    /// The shape for `mode`; when nothing is shown, the pill's seed (or the notch).
    private static func target(_ geometry: IslandGeometry, mode: IslandMode, shown: Bool) -> IslandMorphState {
        if shown { return geometry.morphState(for: mode) }
        return geometry.usesPill ? .pillSeed : geometry.morphState(for: .closed)
    }

    func apply(_ state: IslandSurfaceState) {
        panel.sharingType = state.hideWhileSharing ? .none : .readOnly
        guard state != last else { return }
        let previous = last
        last = state
        let geometry = state.geometry
        let shape = geometry.shape(for: state.mode)
        let target = Self.target(geometry, mode: state.mode, shown: state.shown)
        let opacity: Float = state.shown ? 1 : 0

        guard state.visible else {
            panel.orderOut(nil)
            driver.jump(to: target, geometry: geometry, opacity: opacity)
            present(mode: state.mode, shape: shape, shown: state.shown, animated: false, band: geometry.bandHeight)
            return
        }
        let appearing = !panel.isVisible || previous?.visible == false
        if !state.animated || (!appearing && previous?.geometry != geometry) {
            // Back after unlock or wake, or on a new display geometry (never morphed across): the
            // shape as it is, at once.
            driver.jump(to: target, geometry: geometry, opacity: opacity)
            present(mode: state.mode, shape: shape, shown: state.shown, animated: false, band: geometry.bandHeight)
            if state.shown { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
            return
        }
        if appearing {
            guard state.shown else {
                driver.jump(to: target, geometry: geometry, opacity: 0)
                panel.orderOut(nil)
                return
            }
            // Grows out of the notch (the pill: out of its seed, fading in).
            driver.jump(to: Self.target(geometry, mode: .closed, shown: !geometry.usesPill), geometry: geometry,
                        opacity: geometry.usesPill ? 0 : 1)
            panel.orderFrontRegardless()
        }
        let panel = self.panel
        var leave: (@MainActor () -> Void)?
        if !state.shown { leave = { @MainActor in panel.orderOut(nil) } }
        // Content and hover area follow the shape: with the shape, or, under Reduce Motion while a
        // dissolve still runs, with the dissolve that waits for it.
        driver.morph(to: target, reduceMotion: reduceMotion, opacity: opacity, settled: leave, onStart: { [weak self] in
            self?.present(mode: state.mode, shape: shape, shown: state.shown, animated: true, band: geometry.bandHeight)
        })
    }

    /// Shows `mode`'s content and moves the hover area onto that shape (nothing while hidden).
    private func present(mode: IslandMode, shape: IslandShapeSpec, shown: Bool, animated: Bool, band: CGFloat) {
        stage.present(mode: mode, shape: shape, shown: shown, animated: animated, reduceMotion: reduceMotion)
        root.shapeSize = shown && last?.visible != false ? shape.size : .zero
        root.neck = shape.neck
        root.band = shape.neck == nil ? 0 : band
    }

    func tearDown() {
        driver.cancelSettle()
        driver.placePanel = { _ in }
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
    /// Runs each surface's one settle per morph.
    private let scheduler: any OneShotScheduling

    init(scheduler: any OneShotScheduling = RunLoopScheduler()) {
        self.scheduler = scheduler
    }

    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface {
        IslandWindowSurface(display: display, hud: rendering, events: events, scheduler: scheduler)
    }
}
