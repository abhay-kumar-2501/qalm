import AppKit
import QalmCore
import SwiftUI

/// The Island, the menu bar readout and the Ambient verbs (spec sections 6 and 8, 10B.3).
///
/// One feature switch (`feature.island.enabled`) covers all of it; `island.visible` hides the
/// Island alone so the readout can run without it. With the Island hidden or the feature off no
/// Island window, listener, sensor subscription or one-shot exists (6.6 item 13).
@MainActor public final class IslandFeature: FeatureModule {
    public static let id: FeatureID = .island

    /// What this build of the feature includes. `.full` is the whole app and is the default;
    /// `.islandOnly` is the Island-only app: no menu bar readout, no pill under the system pop-up,
    /// and only music and timers under Activities (the calendar has one switch, Calendar, in the host:
    /// see `follow(_:enabling:in:)`). The Island's own volume and brightness
    /// readouts do not depend on either of the first two.
    public struct Configuration: Sendable, Equatable {
        /// The menu bar readout (its status item, ambient sampling and settings section).
        public var menuBarReadout: Bool
        /// The optional pill under the system pop-up and its settings switch.
        public var levelsPill: Bool
        /// The Activities switches shown in Settings; nil shows every switchable kind.
        public var activityKinds: [ActivityKind]?
        /// The metrics a pin (`island.rightGlyph = .metric`) may show; nil allows any. A pin outside
        /// the list is drawn as the default glyph and hidden from Settings, but never rewritten, so
        /// the full app still has it.
        public var pinnableMetrics: [MetricID]?

        public init(menuBarReadout: Bool, levelsPill: Bool, activityKinds: [ActivityKind]?,
                    pinnableMetrics: [MetricID]? = nil) {
            self.menuBarReadout = menuBarReadout
            self.levelsPill = levelsPill
            self.activityKinds = activityKinds
            self.pinnableMetrics = pinnableMetrics
        }

        /// Everything, as in the full app.
        public static let full = Configuration(menuBarReadout: true, levelsPill: true, activityKinds: nil)
        /// The Island-only app.
        public static let islandOnly = Configuration(menuBarReadout: false, levelsPill: false,
                                                     activityKinds: [.nowPlaying, .timer],
                                                     pinnableMetrics: IslandSensorNeeds.metrics)
    }

    /// Seams for tests: no real windows, notifications or system observers.
    struct Dependencies {
        var island: IslandController.Dependencies
        var makeReadout: @MainActor (AppContext) -> MenuBarReadoutController?
        /// The exact levels beside the system pop-up; nil in tests that do not need it.
        var makeLevels: @MainActor (AppContext) -> LevelsCompanion? = { _ in nil }
        /// The system behind the readout that Settings builds when none runs (tests pass a fake).
        var readoutHost: @MainActor () -> MenuBarReadoutController.Host = { .live() }
        /// Prefetches app icons on launch and activation (live only; tests pass none).
        var observeIconLaunches: @MainActor () -> ObservationToken? = { nil }

        @MainActor static func live() -> Dependencies {
            Dependencies(
                island: IslandController.Dependencies(scheduler: RunLoopScheduler(), clock: { Date() },
                                                      notifier: IslandSystemNotifier(), system: LiveIslandSystem(),
                                                      surfaces: IslandWindowSurfaceFactory(),
                                                      accessibilityPrompt: LiveIslandAccessibilityPrompt(),
                                                      makeNowPlaying: { IslandNowPlayingDetails.live() }),
                makeReadout: { MenuBarReadoutController(context: $0) },
                makeLevels: { LevelsCompanion(hub: $0.sensors, settings: $0.settings,
                                              dependencies: .live(scheduler: RunLoopScheduler())) },
                observeIconLaunches: { IslandAppIcon.observeLaunches() })
        }
    }

    private let context: AppContext
    private let deps: Dependencies
    let configuration: Configuration
    private var started = false
    private var readout: MenuBarReadoutController?
    private var levels: LevelsCompanion?
    private var island: IslandController?
    private var visibleToken: ObservationToken?
    private var alerts: IslandAlerts?
    /// Prefetches an app's icon off the main thread when it launches or comes to the front.
    private var iconToken: ObservationToken?
    /// The readout's text while it has moved to the Island; kept across Island restarts.
    private var fallback: MenuBarReadoutController.IslandFallback?

    public convenience init(context: AppContext) {
        self.init(context: context, configuration: .full)
    }

    public init(context: AppContext, configuration: Configuration) {
        self.context = context
        self.configuration = configuration
        deps = .live()
    }

    init(context: AppContext, dependencies: Dependencies, configuration: Configuration = .full) {
        self.context = context
        self.configuration = configuration
        deps = dependencies
    }

    public func start() {
        guard !started else { return }
        started = true

        let alerts = IslandAlerts(activities: context.activities, notifier: deps.island.notifier,
                                  islandIsShowing: { [weak self] in self?.island?.isShowing ?? false })
        self.alerts = alerts
        alerts.verbs().forEach(context.verbs.register)

        if configuration.menuBarReadout, let readout = deps.makeReadout(context) {
            readout.onIslandFallback = { [weak self] text in
                self?.fallback = text
                self?.island?.fallbackWithoutBattery = text?.withoutBattery
                self?.island?.fallbackText = text?.full
            }
            readout.onPlacementChanged = { [weak self] in self?.island?.remeasureStatusItems() }
            readout.start()
            self.readout = readout
        }

        // The Island shows levels in its wings; an old "next to the pop-up" choice no longer hides them.
        LevelsPlacement.migrateStoredPlacement(in: context.settings)
        iconToken = deps.observeIconLaunches()
        levels = configuration.levelsPill ? deps.makeLevels(context) : nil
        levels?.start()

        visibleToken = context.settings.observe(.islandVisible) { [weak self] visible in
            guard let self, self.started else { return }
            if visible { self.startIsland() } else { self.stopIsland() }
        }
        if context.settings.get(.islandVisible) { startIsland() }
    }

    public func stop() {
        guard started else { return }
        started = false
        visibleToken = nil
        iconToken = nil
        levels?.stop()
        levels = nil
        stopIsland()
        readout?.onIslandFallback = nil
        readout?.onPlacementChanged = nil
        readout?.stop()
        readout = nil
        fallback = nil
        context.verbs.unregisterAll(for: .island)
        alerts = nil
    }

    private func startIsland() {
        guard island == nil else { return }
        readout?.islandCanHost = true
        var islandDeps = deps.island
        islandDeps.pinnableMetrics = configuration.pinnableMetrics.map(Set.init)
        let controller = IslandController(context: context, dependencies: islandDeps)
        controller.fallbackWithoutBattery = fallback?.withoutBattery
        controller.fallbackText = fallback?.full
        island = controller
        controller.onReadoutHostChange = { [weak self] host in self?.readout?.islandCanHost = host }
        controller.start()
    }

    private func stopIsland() {
        island?.stop()
        island = nil
        readout?.islandCanHost = false
    }

    /// Diagnostics (debug builds): Island windows on screen and listeners installed.
    public var diagnostics: IslandDiagnostics { island?.diagnostics ?? .off }

    var controller: IslandController? { island }

    public var commandProviders: [any CommandProvider] { [] }

    /// `island.visible`: the user's own Island on/off, for a host's "Show/Hide Island" menu item.
    public static var visibilityKey: SettingKey<Bool> { .islandVisible }

    /// Keeps one of the Island's activity kinds on while another module's switch is on, for a host
    /// where that switch is the only control (Island-only: Calendar turns the next event on, and the
    /// Island's own calendar switch is not shown). When `source` is on, now or later,
    /// `island.kind.<kind>` is set on; turning `source` off changes nothing. Cancel the token to stop.
    public static func follow(_ source: SettingKey<Bool>, enabling kind: ActivityKind,
                              in settings: any SettingsStoring) -> ObservationToken {
        let enable = { (on: Bool) in
            if on, !settings.get(.islandKindEnabled(kind)) { settings.set(.islandKindEnabled(kind), true) }
        }
        enable(settings.get(source))
        return settings.observe(source) { enable($0) }
    }

    public func makeSettingsView() -> AnyView? { AnyView(settingsView()) }

    func settingsView() -> IslandMenuBarSettingsView {
        var readoutSection: AnyView?
        if configuration.menuBarReadout {
            readoutSection = readout?.makeSettingsSection()
                ?? MenuBarReadoutController(context: context, scheduler: deps.island.scheduler, host: deps.readoutHost()).makeSettingsSection()
        }
        return IslandMenuBarSettingsView(context: context, readoutSection: readoutSection,
                                         showsLevelsPill: configuration.levelsPill,
                                         activityKinds: configuration.activityKinds,
                                         pinnableMetrics: configuration.pinnableMetrics.map(Set.init),
                                         notifier: deps.island.notifier)
    }

    public func menuItems() -> [NSMenuItem] { readout?.fallbackMenuItems ?? [] }
}
