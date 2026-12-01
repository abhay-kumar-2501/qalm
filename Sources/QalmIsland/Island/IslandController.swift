import AppKit
import QalmCore
import SwiftUI

/// Diagnostics counters (spec 6.6 item 13, section 12): with the Island off every one is zero.
public struct IslandDiagnostics: Sendable, Equatable {
    /// Island windows on screen (core, wings, tray, pill on every display).
    public var windowsOnScreen: Int
    /// Activity-bus observers, sensor subscriptions and notification observers the Island holds.
    public var listenersInstalled: Int
    /// Sensor subscriptions among them.
    public var sensorSubscriptions: Int
    /// One-shots pending (arbiter deadline, hover, collapse, pin).
    public var oneShotsPending: Int

    public static let off = IslandDiagnostics(windowsOnScreen: 0, listenersInstalled: 0, sensorSubscriptions: 0,
                                              oneShotsPending: 0)
}

/// The running Island: arbiter, sources, windows per display, pointer handling, occupancy, full
/// screen and lock. Exists only while the Island is on (`island.visible`, and the feature switch);
/// `stop()` removes every window, observer, subscription and one-shot.
@MainActor final class IslandController {
    struct Dependencies {
        var scheduler: any OneShotScheduling
        var clock: @MainActor () -> Date
        var notifier: any IslandNotifying
        var system: any IslandSystemProviding
        var surfaces: any IslandSurfaceMaking
    }

    private struct DisplayEntry {
        let model: IslandDisplayModel
        let surface: any IslandSurface
        let pointer: IslandPointer
    }

    static let tileMetrics: [(label: String, id: MetricID)] = [
        ("PWR", "power.systemLoad"), ("SOC", "thermal.soc.max"), ("CPU", "cpu.load.total"), ("NET", "network.down"),
    ]
    static let perCore: MetricID = "cpu.load.perCore"
    static let batteryPercent: MetricID = "battery.percent"
    static let batteryCharging: MetricID = "battery.isCharging"

    private let context: AppContext
    private let deps: Dependencies
    let content = IslandContentModel()
    private var arbiter = IslandArbiter()
    private let sources: IslandSystemSources
    private var displays: [UInt32: DisplayEntry] = [:]
    private var displayOrder: [UInt32] = []

    private var settingTokens: [ObservationToken] = []
    private var activityToken: ObservationToken?
    private var powerToken: ObservationToken?
    private var systemToken: ObservationToken?
    private var hudToken: ObservationToken?
    private var glyphTokens: [ObservationToken] = []
    private var tilesToken: ObservationToken?
    private var deadlineToken: ObservationToken?
    private var deadline: Date?

    private(set) var isRunning = false
    /// Locked, asleep or screensaver (6.3): windows out, transients discarded, one-shots stopped.
    private(set) var isSuspended = false
    private var fullScreenHidden: Set<UInt32> = []
    private var spans: [UInt32: (left: CGFloat?, right: CGFloat?)] = [:]
    private var menuEdge: IslandMenuEdge?
    private var menuReadGeneration = 0
    private var notifiedUrgent: Set<String> = []

    init(context: AppContext, dependencies: Dependencies) {
        self.context = context
        deps = dependencies
        let system = dependencies.system
        sources = IslandSystemSources(environment: .init(hub: context.sensors, activities: context.activities,
                                                         verbs: context.verbs,
                                                         appName: { system.appName(bundleID: $0) }))
    }

    /// The readout's text while it lives in the right wing (8.2 step 4).
    var fallbackText: String? {
        get { content.fallbackText }
        set {
            guard newValue != content.fallbackText else { return }
            content.fallbackText = newValue
            if isRunning { render() }
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let settings = context.settings
        content.leftGlyph = settings.get(.islandLeftGlyph)
        content.rightGlyph = settings.get(.islandRightGlyph)
        content.rendering = context.hud.rendering
        arbiter = IslandArbiter(config: makeConfig())
        observeSettings()
        hudToken = context.hud.observe { [weak self] rendering in self?.content.rendering = rendering }

        activityToken = context.activities.observe { [weak self] event in self?.handle(event) }
        let now = deps.clock()
        for activity in context.activities.current { arbiter.post(activity, now: now) }

        sources.onFocusChange = { [weak self] _ in self?.configChanged() }
        sources.update(enabled: enabledKinds, needsFocusState: settings.get(.islandQuietInFocus))

        isSuspended = context.power.isScreenAsleepOrLocked
        powerToken = context.power.observe { [weak self] in self?.powerChanged() }
        systemToken = deps.system.observe { [weak self] event in self?.systemEvent(event) }

        if isSuspended { arbiter.discardTransients() } else { updateGlyphSubscriptions() }
        rebuildDisplays()
        refreshOccupancy(readMenu: true)
        render()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        settingTokens.removeAll()
        activityToken = nil
        powerToken = nil
        systemToken = nil
        hudToken = nil
        glyphTokens.removeAll()
        tilesToken = nil
        deadlineToken = nil
        deadline = nil
        sources.onFocusChange = nil
        sources.stop()
        for entry in displays.values {
            entry.pointer.onChange = nil
            entry.pointer.reset()
            entry.surface.tearDown()
        }
        displays.removeAll()
        displayOrder.removeAll()
        arbiter.reset()
        content.presentation = .idle
        fullScreenHidden.removeAll()
        spans.removeAll()
        notifiedUrgent.removeAll()
        menuReadGeneration += 1
    }

    var diagnostics: IslandDiagnostics {
        guard isRunning else { return .off }
        let sensors = sources.subscriptionCount + glyphTokens.count + (tilesToken == nil ? 0 : 1)
        let listeners = (activityToken == nil ? 0 : 1) + sensors + deps.system.observerCount + (powerToken == nil ? 0 : 1)
        let oneShots = (deadlineToken == nil ? 0 : 1) + displays.values.reduce(0) { $0 + $1.pointer.pendingOneShots }
        return IslandDiagnostics(windowsOnScreen: displays.values.reduce(0) { $0 + $1.surface.windowsOnScreen },
                                 listenersInstalled: listeners, sensorSubscriptions: sensors, oneShotsPending: oneShots)
    }

    /// Whether an alert posted now would be seen on the Island.
    var isShowing: Bool {
        isRunning && !isSuspended && displays.keys.contains { !fullScreenHidden.contains($0) }
    }

    /// Display models, for tests and the day-1 harness.
    var displayModels: [IslandDisplayModel] { displayOrder.compactMap { displays[$0]?.model } }

    /// The pointer of a display, for tests.
    func pointer(for displayID: UInt32) -> IslandPointer? { displays[displayID]?.pointer }

    // MARK: Settings

    private var enabledKinds: Set<ActivityKind> {
        Set(ActivityKind.allCases.filter { IslandKinds.isAlwaysOn($0) || context.settings.get(.islandKindEnabled($0)) })
    }

    private func makeConfig() -> IslandArbiter.Config {
        var config = IslandArbiter.Config()
        config.quietInFocus = context.settings.get(.islandQuietInFocus)
        config.focusActive = sources.focusActive
        config.disabledKinds = Set(ActivityKind.allCases).subtracting(enabledKinds)
        config.visibleSurfaces = context.activities.visibleSurfaces
        return config
    }

    private func observeSettings() {
        let settings = context.settings
        var tokens: [ObservationToken] = [
            settings.observe(.islandDisplay) { [weak self] _ in self?.displaysMayHaveChanged() },
            settings.observe(.islandExpandOn) { [weak self] mode in
                self?.displays.values.forEach { $0.pointer.expandOn = mode }
            },
            settings.observe(.islandLeftGlyph) { [weak self] glyph in
                self?.content.leftGlyph = glyph
                self?.glyphsChanged()
            },
            settings.observe(.islandRightGlyph) { [weak self] glyph in
                self?.content.rightGlyph = glyph
                self?.glyphsChanged()
            },
            settings.observe(.islandPillWhenIdle) { [weak self] _ in self?.render() },
            settings.observe(.islandHideWhileSharing) { [weak self] _ in self?.render() },
            settings.observe(.islandQuietInFocus) { [weak self] _ in self?.configChanged() },
        ]
        for kind in ActivityKind.allCases where !IslandKinds.isAlwaysOn(kind) {
            tokens.append(settings.observe(.islandKindEnabled(kind)) { [weak self] _ in self?.configChanged() })
        }
        settingTokens = tokens
    }

    private func configChanged() {
        guard isRunning else { return }
        sources.update(enabled: enabledKinds, needsFocusState: context.settings.get(.islandQuietInFocus))
        arbiter.update(config: makeConfig(), now: deps.clock())
        render()
    }

    private func glyphsChanged() {
        guard isRunning else { return }
        updateGlyphSubscriptions()
        render()
    }

    // MARK: Activities

    private func handle(_ event: ActivityEvent) {
        guard isRunning else { return }
        let now = deps.clock()
        switch event {
        case .posted(let activity):
            let rank = IslandRanking.rank(of: activity)
            if rank.islandClass == .urgent, !isShowing, !notifiedUrgent.contains(activity.id) {
                // Hidden (full screen, locked): an urgent activity becomes a user notification.
                notifiedUrgent.insert(activity.id)
                deps.notifier.notify(title: activity.title, body: Self.notificationBody(activity))
            }
            if isSuspended, activity.lifetime != .ongoing { return }   // transients are discarded while locked
            arbiter.post(activity, now: now)
        case .ended(let id):
            notifiedUrgent.remove(id)
            arbiter.end(id: id, now: now)
        case .expired(let id):
            notifiedUrgent.remove(id)
            arbiter.expire(id: id, now: now)
        case .surfaceChanged:
            // No echo (rule 8): what is showing for that kind goes, and comes back when it closes
            // only if it is ongoing (a suppressed transient is not replayed).
            arbiter.update(config: makeConfig(), now: now)
        }
        render()
    }

    static func notificationBody(_ activity: Activity) -> String {
        if let subtitle = activity.subtitle, !subtitle.isEmpty { return subtitle }
        if case .text(let text) = activity.readout { return text }
        return "qalm"
    }

    // MARK: Rendering

    /// Pushes the arbiter's presentation to every display and re-arms the one deadline.
    private func render() {
        guard isRunning else { return }
        let presentation = arbiter.presentation()
        content.presentation = presentation
        if !isSuspended {
            if arbiter.consumeAutoOpen() {
                for id in displayOrder where !fullScreenHidden.contains(id) { displays[id]?.pointer.autoOpen() }
            }
            // The tray a notice opened closes when the notice's transient ends (it may stay as a badge).
            let noticeShown = presentation.primary.map { $0.rank.isNotice && $0.rank.islandClass != .ongoing } ?? false
            if !noticeShown { displays.values.forEach { $0.pointer.autoOpenEnded() } }
        }
        for id in displayOrder { layout(id) }
        updateTiles()
        scheduleDeadline()
    }

    private func layout(_ id: UInt32) {
        guard let entry = displays[id] else { return }
        let model = entry.model
        let presentation = content.presentation
        let span = spans[id] ?? (nil, nil)
        let wingContent: WingPlanner.Content
        if let primary = presentation.primary {
            wingContent = .live(primary.rank.islandClass, leftWanted: WingPlanner.wantedLeftWidth,
                                rightWanted: WingPlanner.wantedRightWidth(primary.activity.readout, count: primary.count,
                                                                          badges: presentation.badges.count))
        } else {
            let left = idleWidth(content.leftGlyph)
            let right: CGFloat?
            if let text = content.fallbackText {
                right = WingPlanner.wantedFallbackWidth(text)
            } else {
                right = idleWidth(content.rightGlyph)
            }
            wingContent = .idle(leftWanted: left, rightWanted: right)
        }
        let plan = WingPlanner.plan(wingContent, leftSpan: span.left, rightSpan: span.right)
        if model.plan != plan { model.plan = plan }

        let detail = presentation.primary.map { entry in
            (entry.activity.subtitle?.isEmpty == false ? 1 : 0) + (entry.activity.rows.isEmpty ? 0 : 1)
        } ?? 0
        let trayLayout = IslandTrayLayout.make(detailLines: detail, hasOthers: !presentation.trayRows.isEmpty,
                                               hasActions: !content.actions.isEmpty)
        if model.trayLayout != trayLayout { model.trayLayout = trayLayout }
        let expanded = entry.pointer.isExpanded && !isSuspended
        if model.expanded != expanded { model.expanded = expanded }
        let pillShown = model.geometry.usesPill
            && (context.settings.get(.islandPillWhenIdle) || !presentation.isIdle || expanded)
        if model.pillShown != pillShown { model.pillShown = pillShown }

        let visible = !isSuspended && !fullScreenHidden.contains(id)
        entry.surface.apply(IslandSurfaceState(
            visible: visible,
            trayFrame: visible && expanded ? model.geometry.tray(height: trayLayout.height) : nil,
            pillVisible: pillShown,
            hideWhileSharing: context.settings.get(.islandHideWhileSharing)))
    }

    /// The width an idle glyph wants; nil draws no wing (`none`, or a metric the hub lacks).
    private func idleWidth(_ glyph: IslandIdleGlyph) -> CGFloat? {
        switch glyph {
        case .none: return nil
        case .battery, .coreBars: return IslandConstants.idleWingWanted
        case .metric(let id):
            guard let text = content.metricGlyphs[id]?.text else { return nil }
            return max(IslandConstants.idleWingWanted, WingPlanner.wantedFallbackWidth(text))
        }
    }

    private func scheduleDeadline() {
        guard !isSuspended, let next = arbiter.nextDeadline else {
            deadlineToken = nil
            deadline = nil
            return
        }
        if next == deadline, deadlineToken != nil { return }
        deadline = next
        let delay = max(0, next.timeIntervalSince(deps.clock()))
        deadlineToken = deps.scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.deadlineToken = nil
            self.deadline = nil
            self.arbiter.advance(now: self.deps.clock())
            self.render()
        }
    }

    // MARK: Displays

    private func displaysMayHaveChanged() {
        guard isRunning else { return }
        rebuildDisplays()
        refreshOccupancy(readMenu: false)
        render()
    }

    private func rebuildDisplays() {
        let selected = IslandDisplaySelection.select(context.settings.get(.islandDisplay), screens: deps.system.screens)
        let wanted = Dictionary(selected.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, entry) in displays where wanted[id] != entry.model.screen {
            entry.pointer.onChange = nil
            entry.pointer.reset()
            entry.surface.tearDown()
            displays.removeValue(forKey: id)
            spans.removeValue(forKey: id)
            fullScreenHidden.remove(id)
        }
        for screen in selected where displays[screen.id] == nil {
            let model = IslandDisplayModel(content: content, screen: screen)
            let pointer = IslandPointer(scheduler: deps.scheduler, expandOn: context.settings.get(.islandExpandOn))
            let id = screen.id
            pointer.onChange = { [weak self] expanded in
                if expanded { self?.refreshQuickActions() }
                self?.render()
            }
            let events = IslandSurfaceEvents(
                entered: { [weak self] region in self?.displays[id]?.pointer.entered(region) },
                exited: { [weak self] region in self?.displays[id]?.pointer.exited(region) },
                clicked: { [weak self] in self?.displays[id]?.pointer.clickedCore() })
            let surface = deps.surfaces.makeSurface(for: model, rendering: context.hud, events: events)
            displays[id] = DisplayEntry(model: model, surface: surface, pointer: pointer)
        }
        displayOrder = selected.map(\.id).filter { displays[$0] != nil }
    }

    // MARK: Occupancy and full screen

    /// One window-list read: right free spans from status items, full-screen covering windows; and,
    /// on app activation, one Accessibility read of the frontmost app's menu bar.
    private func refreshOccupancy(readMenu: Bool) {
        let system = deps.system
        let windows = system.windowList()
        let primaryHeight = system.primaryScreenHeight
        let items = MenuBarOccupancy.statusItemRects(windows, primaryHeight: primaryHeight)
        let front = system.frontmostPID
        for id in displayOrder {
            guard let model = displays[id]?.model else { continue }
            let geometry = model.geometry
            if let notch = geometry.notch {
                let right = MenuBarOccupancy.rightSpan(notch: notch, band: geometry.band, statusItems: items)
                spans[id] = (leftSpan(for: geometry), right)
            }
            let displayCG = MenuBarOccupancy.cgRect(fromAppKit: geometry.frame, primaryHeight: primaryHeight)
            if MenuBarOccupancy.coversDisplay(windows, frontmostPID: front, displayCG: displayCG) {
                if fullScreenHidden.insert(id).inserted { displays[id]?.pointer.reset() }
            } else {
                fullScreenHidden.remove(id)
            }
        }
        guard readMenu, let pid = front else { return }
        menuReadGeneration += 1
        let generation = menuReadGeneration
        system.readMenuEdge(pid: pid) { [weak self] edge in
            guard let self, self.isRunning, generation == self.menuReadGeneration else { return }
            self.menuEdge = edge
            for id in self.displayOrder {
                guard let geometry = self.displays[id]?.model.geometry else { continue }
                self.spans[id] = (self.leftSpan(for: geometry), self.spans[id]?.right ?? nil)
            }
            self.render()
        }
    }

    private func leftSpan(for geometry: IslandGeometry) -> CGFloat? {
        guard let notch = geometry.notch, let edge = menuEdge else { return nil }
        let y = deps.system.primaryScreenHeight - edge.cgY - 1
        guard geometry.frame.minX <= edge.maxX, edge.maxX <= geometry.frame.maxX,
              geometry.frame.minY <= y, y <= geometry.frame.maxY else { return nil }
        return MenuBarOccupancy.leftSpan(notch: notch, lastMenuTitleMaxX: edge.maxX)
    }

    private func systemEvent(_ event: IslandSystemEvent) {
        guard isRunning else { return }
        switch event {
        case .screensChanged:
            rebuildDisplays()
            refreshOccupancy(readMenu: false)
        case .appActivated:
            displays.values.forEach { $0.pointer.appActivated() }
            if context.settings.get(.islandDisplay) == .main { rebuildDisplays() }
            refreshOccupancy(readMenu: true)
        case .spaceChanged, .appsChanged:
            refreshOccupancy(readMenu: false)
        }
        render()
    }

    // MARK: Lock and sleep

    private func powerChanged() {
        guard isRunning else { return }
        let locked = context.power.isScreenAsleepOrLocked
        if locked, !isSuspended {
            isSuspended = true
            arbiter.discardTransients()
            deadlineToken = nil
            deadline = nil
            glyphTokens.removeAll()
            tilesToken = nil
            for entry in displays.values {
                entry.pointer.reset()
                entry.surface.apply(IslandSurfaceState(visible: false, trayFrame: nil, pillVisible: false,
                                                       hideWhileSharing: context.settings.get(.islandHideWhileSharing)))
            }
            content.presentation = arbiter.presentation()
        } else if !locked, isSuspended {
            isSuspended = false
            // Rebuild from the bus: ongoing activities only (transients were discarded).
            arbiter.reset()
            let now = deps.clock()
            for activity in context.activities.current where activity.lifetime == .ongoing {
                arbiter.post(activity, now: now)
            }
            updateGlyphSubscriptions()
            rebuildDisplays()
            refreshOccupancy(readMenu: true)
            render()
        }
    }

    // MARK: Sensor-backed glyphs and tiles

    /// The idle glyphs' subscriptions: battery at `event`/`passive`, core bars and pinned metrics
    /// at `ambient` (6.5), like the menu bar readout.
    private func updateGlyphSubscriptions() {
        glyphTokens.removeAll()
        guard isRunning, !isSuspended else { return }
        let hub = context.sensors
        let glyphs = [content.leftGlyph, content.rightGlyph]
        if glyphs.contains(.battery) {
            content.batteryPercent = SensorValues.percent(hub.latest(Self.batteryPercent)?.value,
                                                          unit: hub.descriptor(Self.batteryPercent)?.unit)
            content.isCharging = SensorValues.flag(hub.latest(Self.batteryCharging)?.value) ?? false
            if hub.descriptor(Self.batteryCharging) != nil {
                glyphTokens.append(hub.subscribe([Self.batteryCharging], demand: .event) { [weak self] readings in
                    self?.batteryReadings(readings)
                })
            }
            if hub.descriptor(Self.batteryPercent) != nil {
                glyphTokens.append(hub.subscribe([Self.batteryPercent], demand: .passive) { [weak self] readings in
                    self?.batteryReadings(readings)
                })
            }
        }
        if glyphs.contains(.coreBars) {
            content.coreLoads = hub.latest(Self.perCore)?.value.vector ?? []
            if hub.descriptor(Self.perCore) != nil {
                glyphTokens.append(hub.subscribe([Self.perCore], demand: .ambient) { [weak self] readings in
                    guard let loads = readings.last(where: { $0.id == Self.perCore })?.value.vector else { return }
                    if self?.content.coreLoads != loads { self?.content.coreLoads = loads }
                })
            }
        }
        let metrics = Set(glyphs.compactMap(\.metric)).filter { hub.descriptor($0) != nil }
        refreshMetricGlyphs(metrics)
        if !metrics.isEmpty {
            glyphTokens.append(hub.subscribe(metrics, demand: .ambient) { [weak self] _ in
                self?.refreshMetricGlyphs(metrics)
            })
        }
    }

    /// Formats the pinned metrics as the readout does (compact, padded to the descriptor's width,
    /// coloured only at caution and warning). Re-lays out the wings only when a text changed.
    private func refreshMetricGlyphs(_ metrics: Set<MetricID>) {
        let hub = context.sensors
        var next: [MetricID: IslandMetricGlyph] = [:]
        for id in metrics {
            guard let descriptor = hub.descriptor(id) else { continue }
            next[id] = Self.metricGlyph(descriptor: descriptor, value: hub.latest(id)?.value)
        }
        guard next != content.metricGlyphs else { return }
        let widthMayChange = next.mapValues(\.text.count) != content.metricGlyphs.mapValues(\.text.count)
        content.metricGlyphs = next
        if widthMayChange { render() }
    }

    static func metricGlyph(descriptor: MetricDescriptor, value: MetricValue?) -> IslandMetricGlyph {
        let id = descriptor.id
        let output = ReadoutFormatter.output(fields: [ReadoutField(metric: id)], descriptors: [id: descriptor],
                                             values: value.map { [id: $0] } ?? [:], isCharging: false,
                                             compact: true, colorByState: true, level: .full)
        return IslandMetricGlyph(text: output.text, state: output.runs.last?.state ?? .normal)
    }

    private func batteryReadings(_ readings: [MetricReading]) {
        let hub = context.sensors
        for reading in readings {
            if reading.id == Self.batteryPercent {
                let percent = SensorValues.percent(reading.value, unit: hub.descriptor(Self.batteryPercent)?.unit)
                if content.batteryPercent != percent { content.batteryPercent = percent }
            } else if reading.id == Self.batteryCharging {
                let charging = SensorValues.flag(reading.value) ?? false
                if content.isCharging != charging { content.isCharging = charging }
            }
        }
    }

    /// The four tiles subscribe at `live` only while a tray is open, and release on collapse.
    private func updateTiles() {
        let open = !isSuspended && displays.values.contains { $0.pointer.isExpanded }
        guard open else {
            tilesToken = nil
            return
        }
        guard tilesToken == nil else { return }
        refreshTiles()
        let ids = Set(Self.tileMetrics.map(\.id)).filter { context.sensors.descriptor($0) != nil }
        guard !ids.isEmpty else {
            tilesToken = ObservationToken {}
            return
        }
        tilesToken = context.sensors.subscribe(ids, demand: .live) { [weak self] _ in self?.refreshTiles() }
    }

    private func refreshTiles() {
        let hub = context.sensors
        let tiles = Self.tileMetrics.map { tile -> IslandTile in
            guard let descriptor = hub.descriptor(tile.id), let value = hub.latest(tile.id)?.value else {
                return IslandTile(label: tile.label, value: "--", state: nil)
            }
            let state = SensorValues.number(value).map { descriptor.state(for: $0) }
            return IslandTile(label: tile.label, value: HUDFormat.reading(value, descriptor: descriptor), state: state)
        }
        if content.tiles != tiles { content.tiles = tiles }
    }

    // MARK: Quick actions

    /// Registered verbs offered under the tray (only those that exist), plus Settings.
    private func refreshQuickActions() {
        let verbs = context.verbs
        var actions: [IslandQuickAction] = []
        func verbAction(_ id: String, _ title: String, _ symbol: String, _ params: [String: VerbValue]) {
            guard verbs.verb(id) != nil else { return }
            actions.append(IslandQuickAction(id: id, title: title, symbol: symbol) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.context.verbs.run(id, params, context: VerbContext(initiator: .user))
                }
            })
        }
        verbAction("time.startTimer", "5 min", "timer", ["duration": .duration(seconds: IslandConstants.quickTimerSeconds)])
        verbAction("control.keepAwake", "Awake", "cup.and.saucer", [:])
        verbAction("control.setMicMute", "Mute mic", "mic.slash", ["muted": .flag(true)])
        let navigator = context.navigator
        actions.append(IslandQuickAction(id: "island.settings", title: "Settings", symbol: "slider.horizontal.3") {
            navigator.openSettings(.island)
        })
        content.quickActions = actions
    }
}

extension WingPlanner {
    /// Approximate width of one character of the readout's fallback text (micro font).
    static let fallbackCharacterWidth: CGFloat = 5.5

    static func wantedFallbackWidth(_ text: String) -> CGFloat {
        min(CGFloat(text.count) * fallbackCharacterWidth + wingPadding, IslandConstants.activityWingWantedMax)
    }
}
