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

    public init(context: AppContext) {
        self.context = context
        deps = .live()
    }

    init(context: AppContext, dependencies: Dependencies) {
        self.context = context
        deps = dependencies
    }

    public func start() {
        guard !started else { return }
        started = true

        let alerts = IslandAlerts(activities: context.activities, notifier: deps.island.notifier,
                                  islandIsShowing: { [weak self] in self?.island?.isShowing ?? false })
        self.alerts = alerts
        alerts.verbs().forEach(context.verbs.register)

        if let readout = deps.makeReadout(context) {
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
        levels = deps.makeLevels(context)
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
        let controller = IslandController(context: context, dependencies: deps.island)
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

    public func makeSettingsView() -> AnyView? {
        let readoutSection = readout?.makeSettingsSection()
            ?? MenuBarReadoutController(context: context, scheduler: deps.island.scheduler, host: deps.readoutHost()).makeSettingsSection()
        return AnyView(IslandMenuBarSettingsView(context: context, readoutSection: readoutSection,
                                                 notifier: deps.island.notifier))
    }

    public func menuItems() -> [NSMenuItem] { readout?.fallbackMenuItems ?? [] }
}
