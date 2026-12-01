import AppKit
import QalmCore
import SwiftUI

/// What a display's windows should look like right now.
struct IslandSurfaceState: Equatable {
    /// False while locked, asleep, hidden for a full-screen app, or with no Island on this display.
    var visible: Bool
    /// The tray's exact frame while expanded; nil otherwise (ordered out).
    var trayFrame: CGRect?
    /// The no-notch pill is on screen.
    var pillVisible: Bool
    /// `island.hideWhileSharing`: `sharingType = .none`.
    var hideWhileSharing: Bool
}

/// Pointer events from one display's windows.
struct IslandSurfaceEvents {
    var entered: @MainActor (IslandPointer.Region) -> Void
    var exited: @MainActor (IslandPointer.Region) -> Void
    var clicked: @MainActor () -> Void
}

/// One display's Island windows. The live one is `IslandWindowSurface`; tests use a fake.
@MainActor protocol IslandSurface: AnyObject {
    func apply(_ state: IslandSurfaceState)
    func tearDown()
    /// Island windows of this surface currently on screen (Diagnostics).
    var windowsOnScreen: Int { get }
}

@MainActor protocol IslandSurfaceMaking: AnyObject {
    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface
}

// MARK: - Live windows

/// A borderless, non-activating panel at `.statusBar + 1` that never becomes key or main and
/// joins every Space without following apps into full screen (spec 6.2, 6.3).
final class IslandPanel: NSPanel {
    init(acceptsMouse: Bool, shadow: Bool) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        ignoresMouseEvents = !acceptsMouse
        isReleasedWhenClosed = false
        animationBehavior = .none
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func place(_ frame: CGRect) {
        if self.frame != frame { setFrame(frame, display: true) }
    }
}

/// The core's and the tray's view: tracking area `[.mouseEnteredAndExited, .activeAlways]`,
/// clicks without activating qalm (`acceptsFirstMouse`). Draws nothing itself.
final class IslandTrackingView: NSView {
    var onEnter: (@MainActor () -> Void)?
    var onExit: (@MainActor () -> Void)?
    var onClick: (@MainActor () -> Void)?
    /// The pill: every click inside goes to this view (and so to the pointer model), not to SwiftUI.
    var capturesClicks = false
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if capturesClicks, frame.contains(point) { return self }   // `point` is in the superview's coordinates
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// A hosting view whose buttons work on the first click in a non-activating panel.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The three windows of spec 6.2 on one display (`IslandCore`, `IslandWings`, `IslandTray`), or
/// the pill and the tray on a display without a notch.
@MainActor final class IslandWindowSurface: IslandSurface {
    private let display: IslandDisplayModel
    private var core: IslandPanel?
    private var wings: IslandPanel?
    private var pill: IslandPanel?
    private let tray: IslandPanel

    init(display: IslandDisplayModel, hud: HUDEnvironment, events: IslandSurfaceEvents) {
        self.display = display
        let usesPill = display.geometry.usesPill

        tray = IslandPanel(acceptsMouse: true, shadow: true)
        let trayRoot = IslandTrackingView()
        trayRoot.onEnter = { events.entered(.tray) }
        trayRoot.onExit = { events.exited(.tray) }
        Self.embed(IslandHostingView(rootView: IslandTrayView(display: display).islandEnvironment(hud)), in: trayRoot)
        tray.contentView = trayRoot

        if usesPill {
            let panel = IslandPanel(acceptsMouse: true, shadow: false)
            let root = IslandTrackingView()
            root.onEnter = { events.entered(.core) }
            root.onExit = { events.exited(.core) }
            root.onClick = { events.clicked() }
            let host = IslandHostingView(rootView: IslandPillView(display: display).islandEnvironment(hud))
            Self.embed(host, in: root)
            root.capturesClicks = true
            panel.contentView = root
            pill = panel
        } else {
            let corePanel = IslandPanel(acceptsMouse: true, shadow: false)
            let root = IslandTrackingView()
            root.onEnter = { events.entered(.core) }
            root.onExit = { events.exited(.core) }
            root.onClick = { events.clicked() }
            corePanel.contentView = root
            core = corePanel

            let wingsPanel = IslandPanel(acceptsMouse: false, shadow: false)
            wingsPanel.contentView = IslandHostingView(rootView: IslandWingsView(display: display).islandEnvironment(hud))
            wings = wingsPanel
        }
    }

    private static func embed(_ view: NSView, in root: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            view.topAnchor.constraint(equalTo: root.topAnchor),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    private var panels: [IslandPanel] { [core, wings, pill, tray].compactMap { $0 } }

    func apply(_ state: IslandSurfaceState) {
        for panel in panels { panel.sharingType = state.hideWhileSharing ? .none : .readOnly }
        guard state.visible else {
            panels.forEach { $0.orderOut(nil) }
            return
        }
        let geometry = display.geometry
        if let core, let rect = geometry.core {
            core.place(rect)
            if !core.isVisible { core.orderFrontRegardless() }
        }
        if let wings, let rect = geometry.wingsWindowFrame {
            wings.place(rect)
            if !wings.isVisible { wings.orderFrontRegardless() }
        }
        if let pill, let rect = geometry.pill {
            if state.pillVisible {
                pill.place(rect)
                if !pill.isVisible { pill.orderFrontRegardless() }
            } else {
                pill.orderOut(nil)
            }
        }
        if let frame = state.trayFrame {
            tray.place(frame)
            if !tray.isVisible { tray.orderFrontRegardless() }
        } else {
            tray.orderOut(nil)
        }
    }

    func tearDown() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        core = nil
        wings = nil
        pill = nil
    }

    var windowsOnScreen: Int { panels.filter(\.isVisible).count }

    /// Frames of the windows on screen, for the day-1 harness and Diagnostics.
    var frames: [String: CGRect] {
        var out: [String: CGRect] = [:]
        if let core, core.isVisible { out["core"] = core.frame }
        if let wings, wings.isVisible { out["wings"] = wings.frame }
        if let pill, pill.isVisible { out["pill"] = pill.frame }
        if tray.isVisible { out["tray"] = tray.frame }
        return out
    }
}

@MainActor final class IslandWindowSurfaceFactory: IslandSurfaceMaking {
    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface {
        IslandWindowSurface(display: display, hud: rendering, events: events)
    }
}
