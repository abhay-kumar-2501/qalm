import CoreGraphics
import Foundation
import QalmCore
@testable import QalmIsland

/// Power state the test can lock and unlock.
@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode = false {
        didSet { observers.values.forEach { $0() } }
    }
    var isScreenAsleepOrLocked = false {
        didSet { observers.values.forEach { $0() } }
    }
    private var observers: [Int: @MainActor () -> Void] = [:]
    private var next = 0
    var observerCount: Int { observers.count }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        next += 1
        let id = next
        observers[id] = onChange
        return ObservationToken { [weak self] in
            performOnMain { self?.observers.removeValue(forKey: id) }
        }
    }
}

/// The system seam: screens, windows, frontmost app, the menu bar read and the notifications.
@MainActor final class FakeIslandSystem: IslandSystemProviding {
    var screens: [IslandScreen] = [defaultBuiltIn]
    var primaryScreenHeight: CGFloat = 956
    /// The clock's status item at the far right, as on every Mac: the right room is measured, not unknown.
    var windows: [IslandWindowInfo] = [IslandWindowInfo(number: 99, layer: 25, bounds: CGRect(x: 1400, y: 0, width: 70, height: 33),
                                                        ownerPID: 400, ownerName: "Control Center")]
    var frontmostPID: Int32? = 77
    var menuBarAutoHides = false
    var screensHaveSeparateSpaces = true
    /// What Accessibility says about the frontmost app's focused window (nil: not granted).
    var focusedWindowFullScreen: Bool?
    /// The frontmost app's menus end far left of the notch by default (Accessibility granted);
    /// nil is the unread state (a failed read).
    var menuEdge: IslandMenuTitles? = IslandMenuTitles(maxX: 300, cgY: 0)
    /// Without Accessibility the menu read answers `.untrusted`, whatever `menuEdge` says.
    var accessibilityTrusted = true
    /// The apps whose window changes are watched (nil: stopped).
    private(set) var watchedPIDs: [Int32?] = []
    func watchFrontApp(pid: Int32?) { watchedPIDs.append(pid) }
    private(set) var menuReads = 0
    /// The system's own Accessibility flow was asked for (never a real prompt in tests).
    private(set) var accessibilityRequests = 0
    func requestAccessibility() { accessibilityRequests += 1 }
    private var handlers: [Int: @MainActor (IslandSystemEvent) -> Void] = [:]
    private var next = 0

    var observerCount: Int { handlers.count }

    /// Off-main window-list reads asked for. The fake's list is always current, as if every read
    /// had landed at once.
    private(set) var windowReads = 0
    /// Deferred mode: reads land only on `releaseWindowReads()`. Until then `windowList` is the
    /// last landed list (empty and not loaded before the first), as with a slow WindowServer.
    var deferWindowReads = false {
        didSet { if deferWindowReads, !oldValue { landed = landed ?? nil } }
    }
    private var landed: [IslandWindowInfo]??
    private var pendingWindowReads = 0
    var windowList: [IslandWindowInfo] {
        if deferWindowReads { return landed.flatMap { $0 } ?? [] }
        return windows
    }
    var windowListLoaded: Bool { !deferWindowReads || (landed != nil && landed! != nil) }
    func refreshWindowList() {
        windowReads += 1
        if deferWindowReads { pendingWindowReads += 1 }
    }
    /// Delivers the held window reads: the list is now `windows`, and `.windowsChanged` follows.
    func releaseWindowReads() {
        guard pendingWindowReads > 0 else { return }
        pendingWindowReads = 0
        let changed = landed.flatMap { $0 } != windows
        landed = .some(windows)
        if changed { send(.windowsChanged) }
    }
    /// Starts deferred mode with `list` as the last landed list (a stale one).
    func deferWindowReads(staleList list: [IslandWindowInfo]?) {
        deferWindowReads = true
        landed = list.map { .some($0) } ?? nil
    }

    /// Holds menu reads until `releaseMenuReads()`, as a slow Accessibility read would.
    var holdMenuReads = false
    private var heldMenuReads: [@MainActor () -> Void] = []

    func readMenuTitles(pid: Int32, _ completion: @escaping @MainActor @Sendable (IslandMenuRead) -> Void) {
        menuReads += 1
        let answer: IslandMenuRead = !accessibilityTrusted ? .untrusted : menuEdge.map { .titles($0) } ?? .failed
        if holdMenuReads { heldMenuReads.append { completion(answer) } } else { completion(answer) }
    }

    func releaseMenuReads() {
        let held = heldMenuReads
        heldMenuReads.removeAll()
        held.forEach { $0() }
    }

    func readFocusedWindowFullScreen(pid: Int32, _ completion: @escaping @MainActor @Sendable (Bool?) -> Void) {
        completion(focusedWindowFullScreen)
    }

    func observe(_ handler: @escaping @MainActor (IslandSystemEvent) -> Void) -> ObservationToken {
        next += 1
        let id = next
        handlers[id] = handler
        return ObservationToken { [weak self] in
            performOnMain { self?.handlers.removeValue(forKey: id) }
        }
    }

    func send(_ event: IslandSystemEvent) { handlers.values.forEach { $0(event) } }

    func appName(bundleID: String) -> String { bundleID }

    /// A status item window (CG coordinates) at `x` in the primary display's menu bar.
    func addStatusItem(x: CGFloat, width: CGFloat = 30) {
        windows.append(IslandWindowInfo(number: windows.count + 100, layer: 25,
                                        bounds: CGRect(x: x, y: 0, width: width, height: 33),
                                        ownerPID: 400, ownerName: "Control Center"))
    }
}

extension IslandMenuTitles {
    /// The frontmost app's menus as one last title ending at `maxX` (CG coordinates, 40 pt wide):
    /// past the notch's centerline it is a title macOS moved to the right of the notch.
    init(maxX: CGFloat, cgY: CGFloat) {
        self.init(frames: [CGRect(x: maxX - 40, y: cgY, width: 40, height: 24)])
    }
}

/// Records what the controller asks one display's windows to do.
@MainActor final class FakeSurface: IslandSurface {
    let display: IslandDisplayModel
    let events: IslandSurfaceEvents
    private(set) var states: [IslandSurfaceState] = []
    private(set) var tornDown = false

    init(display: IslandDisplayModel, events: IslandSurfaceEvents) {
        self.display = display
        self.events = events
    }

    var last: IslandSurfaceState? { states.last }

    /// Opens the drop-down card as a person does: a click (the bezel bar), then its chevron.
    func openCard() {
        events.clicked()
        events.openDetails()
    }

    func apply(_ state: IslandSurfaceState) { states.append(state) }
    func tearDown() { tornDown = true }

    /// One panel per display, on screen while visible and shown.
    var windowsOnScreen: Int {
        guard !tornDown, let state = last, state.visible, state.shown else { return 0 }
        return 1
    }

    /// The panel frame the live surface would settle on.
    var panelFrame: CGRect? {
        guard let state = last, state.visible, state.shown else { return nil }
        return display.geometry.panelFrame(for: state.mode)
    }
}

@MainActor final class FakeSurfaceFactory: IslandSurfaceMaking {
    private(set) var made: [FakeSurface] = []

    func makeSurface(for display: IslandDisplayModel, rendering: HUDEnvironment, events: IslandSurfaceEvents) -> any IslandSurface {
        let surface = FakeSurface(display: display, events: events)
        made.append(surface)
        return surface
    }

    /// Surfaces not torn down.
    var live: [FakeSurface] { made.filter { !$0.tornDown } }
}

@MainActor final class RecordingNotifier: IslandNotifying {
    private(set) var sent: [(title: String, body: String)] = []
    /// What macOS would say now. `isAuthorized = false` plays "the user turned them off".
    var state: IslandNotificationAccess = .allowed
    /// The answer to the permission prompt, and how often it was shown.
    var grantsOnRequest = true
    private(set) var requests = 0
    var isAuthorized: Bool {
        get { state == .allowed }
        set { state = newValue ? .allowed : .denied }
    }
    func access() async -> IslandNotificationAccess { state }
    func requestAccess() async -> Bool {
        requests += 1
        state = grantsOnRequest ? .allowed : .denied
        return grantsOnRequest
    }
    func deliver(title: String, body: String) async -> Bool {
        guard isAuthorized else { return false }
        sent.append((title, body))
        return true
    }
    func notify(title: String, body: String) {
        if isAuthorized { sent.append((title, body)) }
    }
}

/// The first-time Accessibility prompt: counts and answers on demand; never a window.
@MainActor final class FakeAccessibilityPrompt: IslandAccessibilityPrompting {
    private(set) var presented = 0
    private(set) var dismissed = 0
    private(set) var isUp = false
    private var allow: (@MainActor () -> Void)?
    private var notNow: (@MainActor () -> Void)?

    func present(on geometry: IslandGeometry, allow: @escaping @MainActor () -> Void,
                 notNow: @escaping @MainActor () -> Void) {
        presented += 1
        isUp = true
        self.allow = allow
        self.notNow = notNow
    }

    func dismiss() {
        dismissed += 1
        isUp = false
    }

    func pressAllow() { isUp = false; allow?() }
    func pressNotNow() { isUp = false; notNow?() }
}

/// Everything an Island test needs: a fake context, clock, scheduler, system, windows and notifier.
@MainActor struct IslandHarness {
    let scheduler = ManualScheduler()
    let power = FakePower()
    let system = FakeIslandSystem()
    let surfaces = FakeSurfaceFactory()
    let notifier = RecordingNotifier()
    /// The live waveform meter's Core Audio seam and its 30 Hz tick: never real in tests.
    let tapBackend: FakeTapBackend
    /// Inline by default (results within the call); the watchdog suites pass a real serial queue.
    let tapWorker: AudioTapWorker
    let ticker = FakeTicker()
    /// Core Audio's process list and running apps: empty and fake, never the real Mac's.
    let appSystem = FakeAppSystem()
    let prompt = FakeAccessibilityPrompt()
    /// Who has focus, and every app the Island activates: never the real Mac's.
    let focus = FakeIslandFocus()
    let activities: ActivityCenter
    let verbs = VerbRegistry()
    let base: ReadoutContextHarness

    /// Events play the bezel bar for a few seconds. Off by default here: most suites check the
    /// settled wings right after an event; `IslandBezelTimelineTests` and the symmetry property
    /// test turn it on.
    let autoBezel: Bool

    init(catalog: [MetricDescriptor] = islandDescriptors(), autoBezel: Bool = false,
         tapBackend: FakeTapBackend = FakeTapBackend(), tapWorker: AudioTapWorker = .inline) {
        self.autoBezel = autoBezel
        self.tapBackend = tapBackend
        self.tapWorker = tapWorker
        activities = ActivityCenter(scheduler: scheduler)
        base = ReadoutContextHarness(catalog: catalog, power: power, activities: activities, verbs: verbs)
        base.settings.set(.islandReadoutEnabled, false)
        // Most suites drive the Island by hover ("Open details on hover", the default; set
        // explicitly so they do not depend on it; `IslandClickToOpenTests` covers click).
        base.settings.set(.islandExpandOn, .hover)
    }

    var context: AppContext { base.context }
    var settings: InMemorySettings { base.settings }
    var hub: FakeSensorHub { base.hub }

    var islandDependencies: IslandController.Dependencies {
        let scheduler = self.scheduler
        let backend = tapBackend, worker = tapWorker, ticker = self.ticker, appSystem = self.appSystem, prompt = self.prompt, focus = self.focus
        return IslandController.Dependencies(scheduler: scheduler, clock: { t0.addingTimeInterval(scheduler.now) },
                                             notifier: notifier, system: system, surfaces: surfaces,
                                             accessibilityPrompt: prompt,
                                             makeMeter: { AudioLevelMeter(settings: $0, backend: backend,
                                                                          ticker: { ticker.make($0, $1) },
                                                                          scheduler: scheduler, worker: worker) },
                                             autoBezel: autoBezel, makeAppSystem: { appSystem },
                                             appReads: .inline, focus: focus)
    }

    func makeController() -> IslandController {
        IslandController(context: context, dependencies: islandDependencies)
    }

    func makeFeature() -> IslandFeature {
        IslandFeature(context: context, dependencies: .init(island: islandDependencies, makeReadout: { _ in nil },
                                                       readoutHost: { .fake() }))
    }
}
