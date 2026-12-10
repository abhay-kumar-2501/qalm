import AppKit
import QalmCore
import SwiftUI

/// Diagnostics counters (spec 6.6 item 13, section 12): with the Island off every one is zero.
public struct IslandDiagnostics: Sendable, Equatable {
    /// Island panels on screen (one per display at most).
    public var windowsOnScreen: Int
    /// Activity-bus observers, sensor subscriptions and notification observers the Island holds.
    public var listenersInstalled: Int
    /// Sensor subscriptions among them.
    public var sensorSubscriptions: Int
    /// One-shots pending (arbiter deadline, hover, collapse, pin, the bezel bar settling).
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
        /// The first-time "see app menus" prompt (tests pass a fake; the default shows nothing).
        var accessibilityPrompt: any IslandAccessibilityPrompting = IslandNoAccessibilityPrompt()
        /// The live music waveform's meter, made when the Island starts (tests pass a fake backend).
        var makeMeter: @MainActor (any SettingsStoring) -> AudioLevelMeter = { AudioLevelMeter(settings: $0) }
        /// The music face's optional player adapters (Spotify, Music: title, artist, cover). nil
        /// (the default, and every test that does not pass fakes): the generic face only.
        var makeNowPlaying: @MainActor () -> IslandNowPlayingDetails? = { nil }
        /// Events show their details along the bezel for a few seconds (always on in the app; suites
        /// that check the settled wings right after an event turn it off).
        var autoBezel = true
        /// Core Audio's process list, running apps and LaunchServices behind the app directory
        /// (tests pass a fake: the real Mac's audio must never reach them).
        var makeAppSystem: @MainActor () -> any IslandAppSystem = { LiveIslandAppSystem() }
        /// Where the app directory's system reads run: off the main thread in the app; tests
        /// whose fake answers at once run them in place.
        var appReads: IslandBackground = .serial("qalm.island.apps")
        /// The metrics a pin may show (`IslandFeature.Configuration.pinnableMetrics`); nil allows any.
        var pinnableMetrics: Set<MetricID>?
        /// Who had focus when the card was clicked, and giving it back (tests pass a fake).
        var focus: any IslandFocusRestoring = LiveIslandFocus()
    }

    private struct DisplayEntry {
        let model: IslandDisplayModel
        let surface: any IslandSurface
        let pointer: IslandPointer
    }

    static let batteryPercent: MetricID = "battery.percent"
    static let batteryCharging: MetricID = "battery.isCharging"
    static let powerSource: MetricID = "power.source"
    static let timeRemaining: MetricID = "battery.timeRemaining"
    static let adapterWatts: MetricID = "power.adapter.watts"
    static let systemLoad: MetricID = "power.systemLoad"
    static let cycles: MetricID = "battery.cycles"
    static let health: MetricID = "battery.health"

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
    /// The hub's catalogue: discovery is asynchronous and may land after `start()`.
    private var catalogToken: ObservationToken?
    private var glyphTokens: [ObservationToken] = []
    /// The battery: listened to (`event` and `passive`, never a timer) while the Island runs.
    private var batteryTokens: [ObservationToken] = []
    /// Live draw (`live`) and cycles and health (`slow`), only while an Island is open.
    private var batteryDetailTokens: [ObservationToken] = []
    /// Low Power Mode as last seen, to announce a toggle.
    private var lastLowPower: Bool?
    private var deadlineToken: ObservationToken?
    private var deadline: Date?
    /// While set, an event's details show along the bezel (`IslandConstants.bezelSeconds`); when it
    /// fires the bar settles back into the compact wings. Re-armed by every new event (extends;
    /// rapid events are one expansion whose content updates in place).
    private var autoBezelToken: ObservationToken?
    /// Each activity's last event signature (`bezelSignature`): a re-post that says the same thing
    /// (a charging percentage tick, a media update) is not a new event.
    private var bezelSignatures: [String: String] = [:]
    /// When each kind of event last played the bar (`bezelKind`), for `bezelKindInterval`.
    private var lastBezelByKind: [String: Date] = [:]
    /// When the bar's current run began (its first event), for `bezelMaximumRun`.
    private var autoBezelRunStart: Date?

    private(set) var isRunning = false
    /// Locked, asleep or screensaver (6.3): windows out, transients discarded, one-shots stopped.
    private(set) var isSuspended = false
    /// Notices posted while locked or asleep (transients are otherwise dropped then): shown on unlock.
    private var noticesWhileSuspended: [Activity] = []
    /// Each display's menu bar, from the shared `MenuBarPresence` signal: shown, auto-hidden on a
    /// desktop (everything but idle faces) or full screen (live activities only).
    private var menuBarStates: [UInt32: MenuBarState] = [:]
    /// One re-read of the window list 0.5 s after a Space change or an app activation: the
    /// full-screen transition may still be animating at the first read. Each of those events
    /// re-arms it (S3); a display change, suspend or stop cancels it; it never repeats.
    private var occupancyRecheck: ObservationToken?
    /// One status-item re-measure after a burst of move/resize notifications (trailing debounce).
    private var statusItemsRemeasure: ObservationToken?
    /// The next window-list read while the Island is out (`liveRecheckBackoff`, C1).
    private var liveRecheck: ObservationToken?
    /// Where the re-check is in `liveRecheckBackoff`: a re-read that finds the same spans moves it
    /// on (2, 4, 8, then 15 s for as long as nothing changes); an app switch, a display change, a
    /// change in what shows, or spans that changed put it back to the first step.
    private var liveRecheckStep = 0
    /// The backoff was reset: the pending re-check (maybe 15 s away) is re-armed at the first step.
    private var liveRecheckRestart = false
    /// The activities shown when the re-check last looked (primary, badges, tray): a new one or one
    /// gone resets the backoff; a re-post that changes only a value (a charging tick) does not.
    private var liveRecheckActivities: [String] = []
    /// The displays whose clicked (pinned) card shows now: only it may take the keyboard (Esc, ⌘W, ✕).
    private var closableCards: Set<UInt32> = []
    /// The frontmost app and whether qalm was active, recorded at the last click on the Island.
    private var clickFocus: IslandFocusRecord?
    /// The same, for the pinned card showing now: given back when it closes.
    private var cardFocus: IslandFocusRecord?
    /// The frontmost app's focused window is in full screen (`AXFullScreen`), read on events
    /// while the menu bar auto-hides; nil without Accessibility (N1).
    private var frontmostFullScreen: Bool?
    private var fullScreenReadGeneration = 0
    /// The free spans beside the notch, measured while the menu bar shows. A hidden bar (full
    /// screen, auto-hide) keeps the last spans measured while it showed: the window list then has
    /// no menu bar or status items, and that absence is not "no room".
    private var spans: [UInt32: Spans] = [:] {
        didSet { if spans != oldValue { resetLiveRecheckBackoff() } }
    }
    /// The re-reads of the window list after a mic, camera or call started or ended
    /// (`IslandConstants.indicatorSettleReads`), while macOS fades its indicator in or out.
    private var indicatorRemeasure: ObservationToken?
    /// The window list was read in the current render (a geometry change reads it at most once).
    private var spansReadThisRender = false
    /// When the window list was last read for the spans (a shape change right after a read skips it).
    private var lastSpansRead = Date.distantPast

    /// One display's free spans beside the notch from the status items and never-cover rules
    /// (`MenuBarOccupancy.neverCoverSpans`; `IslandPlanner.room` turns a span into room): `right`
    /// and `statusLeft` keep every status item and privacy indicator clear (every state but the
    /// event bar); `eventRight` only system items and indicators (the 3-second event bar). The
    /// menu titles' spans are added where they are used (`measuredSpans`).
    private struct Spans: Equatable {
        var right: CGFloat?
        var statusLeft: CGFloat?
        var eventRight: CGFloat?
    }
    /// The frontmost app's menu titles (Accessibility); nil when not read (no Accessibility, a
    /// failed read, an app just activated whose titles were never read): then the menus count as
    /// reaching the notch and nothing shows beside it.
    private var menuTitles: IslandMenuTitles?
    /// The titles last read per app: PROVISIONAL. On an app switch the cached titles are planned
    /// with (the wings keep their width, no flicker to the notch and back); the fresh read always
    /// replaces them, and a narrower answer animates in. An uncached app is unread (notch only).
    /// Dropped when the app quits and when a read comes back untrusted or failed.
    private var menuTitlesByPID: [Int32: IslandMenuTitles] = [:]
    /// A menu is being tracked in some app (HIToolbox notifications): hover opens nothing. Cleared
    /// on the end notification, an app activation, or `menuTrackingTimeout` without an end (a
    /// missed end notification must not keep hover off).
    private var menuTracking = false
    private var menuTrackingReset: ObservationToken?
    private var menuReadGeneration = 0
    /// Whether qalm may read other apps' menus, as the last menu read (off main) found; nil until
    /// one lands. Without it the safe rule applies: unread menus count as reaching the notch.
    private var axTrusted: Bool?
    /// The first-time prompt is on screen.
    private var axPromptShown = false
    /// The prompt may show only once something real happened after start: an activity arrived
    /// or the person used the Island. Never from the first read or render after launch.
    private var axOfferArmed = false
    private var notifiedUrgent: Set<String> = []
    /// Widest value seen per activity while it shows, so a readout never narrows (no jitter).
    private var widestValue: [String: CGFloat] = [:]
    /// The live music waveform's meter, while the Island runs: started for the music face, told
    /// on every show and hide whether the Island is visible, so a tap exists only while music
    /// shows on a visible Island (and the switch and permission allow it).
    private(set) var meter: AudioLevelMeter?
    /// The next layout puts back what was showing without the morph or entrance (after unlock or
    /// wake an unchanged state never replays its animation).
    private var quietNextLayout = false
    /// The face last planned; a new one re-reads the status items first (seen on device: qalm's own
    /// readout item appeared after the last read, and a wing covered it).
    private var plannedKey: String?
    #if QALM_ISLAND_DEMO
    #if !DEBUG
    #error("QALM_ISLAND_DEMO is for local debug builds only: it must never reach a release build.")
    #endif
    private var demoToken: NSObjectProtocol?
    #endif

    init(context: AppContext, dependencies: Dependencies) {
        self.context = context
        deps = dependencies
        let system = dependencies.system
        let nowPlaying = dependencies.makeNowPlaying()
        content.nowPlaying = nowPlaying
        sources = IslandSystemSources(environment: .init(hub: context.sensors, activities: context.activities,
                                                         verbs: context.verbs,
                                                         appName: { system.appName(bundleID: $0) },
                                                         scheduler: dependencies.scheduler,
                                                         apps: IslandAppDirectory(system: dependencies.makeAppSystem(),
                                                                                   background: dependencies.appReads),
                                                         nowPlaying: nowPlaying))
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

    /// The readout's text without the fields the battery face shows (V7), for the expanded Island.
    var fallbackWithoutBattery: String? {
        get { content.fallbackWithoutBattery }
        set {
            guard newValue != content.fallbackWithoutBattery else { return }
            content.fallbackWithoutBattery = newValue
            if isRunning { render() }
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let settings = context.settings
        content.rendering = context.hud.rendering
        content.onActionRun = { [weak self] notice in self?.actionRan(endingNotice: notice) }
        content.noticeActionRole = { [weak self] activityID, actionID in
            self?.context.notices.islandRole(ofAction: actionID, activityID: activityID)
        }
        arbiter = IslandArbiter(config: makeConfig())
        let meter = deps.makeMeter(settings)
        self.meter = meter
        content.meter = meter
        observeSettings()
        hudToken = context.hud.observe { [weak self] rendering in self?.content.rendering = rendering }

        activityToken = context.activities.observe { [weak self] event in self?.handle(event) }
        // The Island may start before the hub has discovered its probes: every subscription is
        // made regardless, and when the catalogue lands the sources and glyphs re-read the state.
        catalogToken = context.sensors.observeCatalog { [weak self] in self?.catalogChanged() }
        let now = deps.clock()
        for activity in context.activities.current { arbiter.post(activity, now: now) }

        sources.onFocusChange = { [weak self] _ in self?.configChanged() }
        sources.update(enabled: enabledKinds, needsFocusState: settings.get(.islandQuietInFocus))

        isSuspended = context.power.isScreenAsleepOrLocked
        powerToken = context.power.observe { [weak self] in self?.powerChanged() }
        systemToken = deps.system.observe { [weak self] event in self?.systemEvent(event) }

        lastLowPower = context.power.isLowPowerMode
        if isSuspended { arbiter.discardTransients() } else {
            updateGlyphSubscriptions()
            updateBatterySubscriptions()
        }
        axTrusted = nil
        rebuildDisplays()
        refreshOccupancy(readMenu: true)
        deps.system.watchFrontApp(pid: isSuspended ? nil : deps.system.frontmostPID)
        render()
        #if QALM_ISLAND_DEMO
        installDemoHook()
        #endif
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        noticesWhileSuspended.removeAll()
        #if QALM_ISLAND_DEMO
        if let demoToken { DistributedNotificationCenter.default().removeObserver(demoToken) }
        demoToken = nil
        #endif
        if lastReadoutHost == true { onReadoutHostChange?(false) }
        lastReadoutHost = nil
        meter?.stop(immediately: true)
        meter?.setIslandVisible(false)
        meter = nil
        content.meter = nil
        quietNextLayout = false
        plannedKey = nil
        settingTokens.removeAll()
        activityToken = nil
        catalogToken = nil
        powerToken = nil
        systemToken = nil
        hudToken = nil
        glyphTokens.removeAll()
        batteryTokens.removeAll()
        batteryDetailTokens.removeAll()
        lastLowPower = nil
        deadlineToken = nil
        deadline = nil
        autoBezelToken = nil
        autoBezelRunStart = nil
        menuTracking = false
        menuTrackingReset = nil
        bezelSignatures.removeAll()
        lastBezelByKind.removeAll()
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
        arbiter.forgetEchoes()   // switched off, not suspended: a notice may show again next time
        content.presentation = .idle
        content.onActionRun = nil
        content.noticeActionRole = nil
        menuBarStates.removeAll()
        occupancyRecheck = nil
        statusItemsRemeasure = nil
        liveRecheck = nil
        indicatorRemeasure = nil
        liveRecheckStep = 0
        liveRecheckRestart = false
        liveRecheckActivities = []
        closableCards.removeAll()
        clickFocus = nil
        if let record = cardFocus {
            cardFocus = nil
            restoreFocus(record)
        }
        frontmostFullScreen = nil
        fullScreenReadGeneration += 1
        spans.removeAll()
        notifiedUrgent.removeAll()
        widestValue.removeAll()
        content.pinnedMetric = nil
        menuReadGeneration += 1
        menuTitles = nil
        menuTitlesByPID.removeAll()
        deps.system.watchFrontApp(pid: nil)
        dismissAccessibilityPrompt()
        axOfferArmed = false
        axTrusted = nil
    }

    var diagnostics: IslandDiagnostics {
        guard isRunning else { return .off }
        let sensors = sources.subscriptionCount + glyphTokens.count + batteryTokens.count + batteryDetailTokens.count
        let listeners = (activityToken == nil ? 0 : 1) + (catalogToken == nil ? 0 : 1) + sensors
            + deps.system.observerCount + (powerToken == nil ? 0 : 1)
        let oneShots = (deadlineToken == nil ? 0 : 1) + (autoBezelToken == nil ? 0 : 1) + (occupancyRecheck == nil ? 0 : 1)
            + (statusItemsRemeasure == nil ? 0 : 1) + (indicatorRemeasure == nil ? 0 : 1)
            + (menuTrackingReset == nil ? 0 : 1) + (liveRecheck == nil ? 0 : 1) + sources.pendingOneShots
            + displays.values.reduce(0) { $0 + $1.pointer.pendingOneShots }
        return IslandDiagnostics(windowsOnScreen: displays.values.reduce(0) { $0 + $1.surface.windowsOnScreen },
                                 listenersInstalled: listeners, sensorSubscriptions: sensors, oneShotsPending: oneShots)
    }

    /// Whether an alert posted now would be seen on the Island: an alert is a live activity, which
    /// shows even where the menu bar is hidden (round 2 A5).
    var isShowing: Bool {
        isRunning && !isSuspended && !displays.isEmpty
    }

    /// Whether `id` is drawn now: everywhere while the menu bar shows or auto-hides (there the
    /// idle Island stays the bare notch, so it can still be hovered, S2); in full screen only for
    /// a live activity (a transient, an urgent one, a timer), never an idle face (A4, A5).
    private func isVisible(_ id: UInt32) -> Bool {
        guard !isSuspended else { return false }
        switch menuBarStates[id] ?? .shown {
        case .shown, .autoHidden: return true
        case .fullScreen: return showsLiveActivity
        }
    }

    private func isFullScreen(_ id: UInt32) -> Bool { menuBarStates[id] == .fullScreen }

    /// An action in the expanded Island ran: it closes (B9). A notice's action is its answer, so the
    /// notice also leaves the Island at once, even if the bus had already let it go (then the bus
    /// sends no `ended`, and it would otherwise linger until its echo ran out).
    private func actionRan(endingNotice notice: String?) {
        if let notice {
            arbiter.end(id: notice, now: deps.clock())
        }
        displays.values.forEach { $0.pointer.actionRan() }
        render()
    }

    private var showsLiveActivity: Bool {
        guard let primary = content.presentation.primary, !content.collapsedFaceIsIdle else { return false }
        return primary.rank.islandClass == .transient || primary.rank.islandClass == .urgent
            || primary.activity.kind == .timer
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
            settings.observe(.islandRightGlyph) { [weak self] _ in self?.glyphsChanged() },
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
        // Focus turning on ends a bar an event had put out (events never play it in Focus).
        if sources.focusActive { endAutoBezel() }
        sources.update(enabled: enabledKinds, needsFocusState: context.settings.get(.islandQuietInFocus))
        arbiter.update(config: makeConfig(), now: deps.clock())
        render()
    }

    /// Discovery finished (or hardware changed): install what needed the catalogue (Focus, the
    /// pinned metric) and let every source re-state its activity from the values now known. The
    /// existing subscriptions stay as they are, so nothing is subscribed twice.
    private func catalogChanged() {
        // A rebuild (a Sensors option, "Try again") first empties the catalogue, then discovers
        // again: the empty interim is ignored so nothing flickers; the real one follows.
        guard isRunning, !context.sensors.catalog.isEmpty else { return }
        sources.update(enabled: enabledKinds, needsFocusState: context.settings.get(.islandQuietInFocus))
        sources.catalogChanged()
        arbiter.update(config: makeConfig(), now: deps.clock())
        if !isSuspended { updateGlyphSubscriptions() }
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
            axOfferArmed = true     // real content arrived after start
            let rank = IslandRanking.rank(of: activity)
            if rank.islandClass == .urgent, !isShowing, !notifiedUrgent.contains(activity.id) {
                // Hidden (full screen, locked): an urgent activity becomes a user notification.
                notifiedUrgent.insert(activity.id)
                deps.notifier.notify(title: activity.title, body: Self.notificationBody(activity))
            }
            if isSuspended, activity.lifetime != .ongoing {
                // Transients are discarded while locked, but a notice is kept for the unlock.
                if rank.isNotice {
                    noticesWhileSuspended.removeAll { $0.id == activity.id }
                    noticesWhileSuspended.append(activity)
                }
                return
            }
            arbiter.post(activity, now: now)
            noteBezelEvent(activity)
        case .ended(let id):
            bezelSignatures.removeValue(forKey: id)
            notifiedUrgent.remove(id)
            noticesWhileSuspended.removeAll { $0.id == id }
            arbiter.end(id: id, now: now)
        case .expired(let id):
            bezelSignatures.removeValue(forKey: id)
            notifiedUrgent.remove(id)
            // A notice does not outlive its lifetime: one that expired while locked is not replayed.
            noticesWhileSuspended.removeAll { $0.id == id }
            arbiter.expire(id: id, now: now)
        case .surfaceChanged:
            // No echo (rule 8): what is showing for that kind goes, and comes back when it closes
            // only if it is ongoing (a suppressed transient is not replayed).
            arbiter.update(config: makeConfig(), now: now)
        }
        if Self.touchesPrivacyIndicator(event) { privacyIndicatorMayChange() }
        render()
    }

    // MARK: Never cover (design spec 6)

    /// A mic, camera or call started or ended: macOS shows or removes its privacy indicator.
    static func touchesPrivacyIndicator(_ event: ActivityEvent) -> Bool {
        switch event {
        case .posted(let activity): activity.kind == .privacy
        case .ended(let id), .expired(let id): id.hasPrefix("privacy.")
        case .surfaceChanged: false
        }
    }

    /// The microphone, camera or a call is on: macOS shows (or is about to show) its indicator.
    var privacyActive: Bool {
        context.activities.current.contains { $0.kind == .privacy && $0.lifetime == .ongoing }
    }

    /// Re-reads the window list now, in the same turn as the activity's own render, so the wings
    /// give way in the frame the activity shows (the reserve covers an indicator the list does not
    /// have yet), then once or twice more while macOS fades the indicator in or out. One-shots,
    /// never a poll.
    private func privacyIndicatorMayChange() {
        guard !isSuspended else { return }
        refreshSpans()
        scheduleIndicatorRemeasure(step: 0)
    }

    /// The `step`th settle read of `IslandConstants.indicatorSettleReads` (delays from the change).
    private func scheduleIndicatorRemeasure(step: Int) {
        let reads = IslandConstants.indicatorSettleReads
        guard step < reads.count else {
            indicatorRemeasure = nil
            return
        }
        let delay = reads[step] - (step == 0 ? 0 : reads[step - 1])
        indicatorRemeasure = deps.scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return }
            self.indicatorRemeasure = nil
            let before = self.spans
            self.refreshSpans()
            self.scheduleIndicatorRemeasure(step: step + 1)
            if self.spans != before { self.render() }
        }
    }

    // MARK: Details along the bezel

    /// What makes a post an event that shows its details along the bezel: the charger connected or
    /// disconnected, music starting to play (or another app's), a call or the mic or camera
    /// starting, a timer done. Nil for anything else (volume, brightness, a charging tick, a
    /// pause). Notices come from the arbiter (`consumeAutoOpen`), once per notice.
    static func bezelSignature(_ activity: Activity) -> String? {
        let id = activity.id
        if id == "power.plug" { return id + (IslandPowerSource.isConnect(activity) ? ".connect" : ".disconnect") }
        if activity.kind == .nowPlaying {
            guard activity.readout != .text(IslandMediaSource.pausedText) else { return nil }
            return id + "|" + activity.title
        }
        if id == "privacy.call" || id == "privacy.call.started" || id == "privacy.mic.started"
            || id == "privacy.camera.started" { return id }
        if id == "timer.finished" || id.hasPrefix("timer.finished.") { return id }
        return nil
    }

    /// The kind an event is rate-limited by (`bezelKindInterval`).
    static func bezelKind(_ activity: Activity) -> String {
        if activity.id == "power.plug" { return "power" }
        if activity.kind == .nowPlaying { return "music" }
        if activity.kind == .privacy { return "privacy" }
        if activity.id.hasPrefix("timer.") { return "timer" }
        return "notice"
    }

    /// A post that is a new event (its signature changed) and is now the primary plays the bezel bar.
    /// A pause keeps the music's signature, so resuming within the media grace (the activity is
    /// still posted, "Paused") is not a new event; after the grace it ends and a new start is.
    private func noteBezelEvent(_ activity: Activity) {
        let signature = Self.bezelSignature(activity)
        let previous = bezelSignatures[activity.id]
        if let signature {
            bezelSignatures[activity.id] = signature
        } else if activity.kind != .nowPlaying {
            bezelSignatures.removeValue(forKey: activity.id)
        }
        guard let signature, signature != previous, arbiter.presentation().primary?.id == activity.id else { return }
        startAutoBezel(kind: Self.bezelKind(activity))
    }

    /// Shows the primary's details along the bezel for `bezelSeconds`, or extends the showing ones,
    /// never past `bezelMaximumRun` from the run's first event. The same kind plays it at most once
    /// in `bezelKindInterval`. Never in Focus (as notices never open themselves in Focus), never
    /// while locked; where the bar cannot show (full screen, an auto-hidden bar, no notch, a side
    /// under `bezelAutoMinimumSide`) the layout keeps the wings.
    private func startAutoBezel(kind: String) {
        guard deps.autoBezel, !isSuspended, !sources.focusActive else { return }
        let now = deps.clock()
        if let last = lastBezelByKind[kind], now.timeIntervalSince(last) < IslandConstants.bezelKindInterval { return }
        lastBezelByKind[kind] = now
        let start = autoBezelToken == nil ? now : (autoBezelRunStart ?? now)
        autoBezelRunStart = start
        let end = min(now.addingTimeInterval(IslandConstants.bezelSeconds),
                      start.addingTimeInterval(IslandConstants.bezelMaximumRun))
        let delay = end.timeIntervalSince(now)
        guard delay > 0 else { return }
        autoBezelToken = deps.scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.autoBezelToken = nil
            self.autoBezelRunStart = nil
            self.render()
        }
    }

    /// Ends a bar an event put out (a click on it, a Space change, Focus).
    private func endAutoBezel() {
        autoBezelToken = nil
        autoBezelRunStart = nil
    }

    /// Who has focus at a click on the Island (before anything opens), for the pinned card.
    private func recordClickFocus() {
        guard cardFocus == nil else { return }
        clickFocus = currentFocus()
    }

    /// A click on the Island. While the bar shows only because of an event, the click ends it
    /// (back to the wings) instead of pinning it; otherwise the pointer handles it.
    private func clicked(_ id: UInt32) {
        guard let entry = displays[id] else { return }
        axOfferArmed = true
        offerAccessibilityIfNeeded()
        // Unpinned: the event's bar, or one the hover dwell opened while it showed. Closing it
        // with the pointer still inside keeps hover from reopening it until the pointer leaves.
        // Decided before the window list is read: a click on the bar always ends it, whatever
        // that read finds.
        if isAutoBezelActive, entry.model.mode.isBezel, !entry.pointer.isPinned {
            endAutoBezel()
            entry.pointer.escape()
            render()
            return
        }
        refreshBeforeOpening(id)
        guard let pointer = displays[id]?.pointer else { return }
        let wasPinned = pointer.isPinned
        pointer.clicked()
        // A click on the hover card pins it in place (the pointer reports no change of shape):
        // laid out again so the pinned card takes its ✕ and the keyboard.
        if pointer.isExpanded, pointer.isPinned != wasPinned { render() }
    }

    /// Hover and a click may open the bar or the card: the window list is read first, so it opens
    /// at a width that leaves clear an item or indicator that came without any event (C1), and
    /// the hover and click rules (`hoverMayOpen`, `clickOpensCard`) are planned on that read.
    /// The read goes through the shared reader (off the main thread); the pointer entering reads
    /// at most once per `openReadInterval` (`minimumInterval`), however often it comes and goes
    /// (the bar opens only after the dwell, whose shape change reads again).
    private func refreshBeforeOpening(_ id: UInt32, minimumInterval: Double = 0) {
        guard isRunning, !isSuspended, displays[id]?.pointer.isOpen == false,
              deps.clock().timeIntervalSince(lastSpansRead) >= minimumInterval else { return }
        let before = spans
        refreshSpans()
        // The menus too: an app may have changed its menu bar without any event (a document
        // opened, a mode switched). The cached titles stand provisionally until the read lands.
        readMenus(pid: deps.system.frontmostPID)
        if spans != before { render() }
    }

    /// The bezel bar is out because of an event.
    var isAutoBezelActive: Bool { autoBezelToken != nil }

    static func notificationBody(_ activity: Activity) -> String {
        if let subtitle = activity.subtitle, !subtitle.isEmpty { return subtitle }
        if case .text(let text) = activity.readout { return text }
        return "qalm"
    }

    // MARK: Readout host

    /// Told when `canHostReadout` changes (and once at the first render).
    var onReadoutHostChange: (@MainActor (Bool) -> Void)?
    private var lastReadoutHost: Bool?

    /// Whether the Island can show qalm's readout where the active menu bar is: it is running and
    /// not suspended or hidden from screen sharing, and the display holding that menu bar (the main
    /// display) has an Island, with a notch or with the idle pill on, and its bar showing.
    var canHostReadout: Bool {
        guard isRunning, !isSuspended, !context.settings.get(.islandHideWhileSharing) else { return false }
        guard let main = deps.system.screens.first(where: \.isMain) ?? deps.system.screens.first,
              let entry = displays[main.id], displayOrder.contains(main.id), !barHidden(main.id) else { return false }
        return entry.model.geometry.notch != nil || context.settings.get(.islandPillWhenIdle)
    }

    private func syncReadoutHost() {
        let host = canHostReadout
        guard host != lastReadoutHost else { return }
        lastReadoutHost = host
        onReadoutHostChange?(host)
    }

    // MARK: Rendering

    /// Pushes the arbiter's presentation to every display and re-arms the one deadline.
    private func render() {
        guard isRunning else { return }
        spansReadThisRender = false
        let presentation = arbiter.presentation()
        content.presentation = presentation
        if !isSuspended {
            // No event opens the detail card by itself (plug, charge complete, media, readout,
            // notices, any post): a notice shows along the bezel for a few seconds (the arbiter
            // never signals one in Focus); the card opens only from the bar's chevron.
            if arbiter.consumeAutoOpen() { startAutoBezel(kind: "notice") }
        }
        let shownKey = presentation.primary?.id ?? "idle"
        widestValue = widestValue.filter { $0.key == shownKey }
        if shownKey != plannedKey {
            plannedKey = shownKey
            // A status item may have appeared or widened since the last event (the readout's own
            // item, an app's): one window-list read before the new face is planned.
            if !isSuspended { refreshSpans() }
        }
        refreshBattery(rerender: false)
        if displays.values.contains(where: { $0.pointer.isExpanded }) { refreshQuickActions() }
        let shownActivities = ([presentation.primary].compactMap { $0 } + presentation.badges + presentation.trayRows).map(\.id)
        if shownActivities != liveRecheckActivities {
            liveRecheckActivities = shownActivities
            resetLiveRecheckBackoff()
        }
        for id in displayOrder { layout(id) }
        syncCardFocus()
        quietNextLayout = false
        syncReadoutHost()
        syncMeter()
        updateBatteryDetails()
        scheduleDeadline()
        syncLiveRecheck()
        offerAccessibilityIfNeeded()
    }

    // MARK: Accessibility (seeing app menus)

    /// Asks once, the first time wings would show if the menus were readable but are not: a small
    /// prompt under the notch with "Allow" and "Not now". Never during start, never while locked,
    /// never again once asked (the answer is the stored flag; Settings can ask again). qalm never
    /// presses either button.
    private func offerAccessibilityIfNeeded() {
        // A prompt up while no bar shows anywhere (full screen) is taken down; unanswered, it
        // comes back when wings wait on the menus again.
        if axPromptShown, displayOrder.allSatisfy({ barHidden($0) || !isVisible($0) }) { dismissAccessibilityPrompt() }
        guard axOfferArmed, axTrusted == false, !axPromptShown, !isSuspended,
              !context.settings.get(.islandAccessibilityAsked) else { return }
        guard let id = displayOrder.first(where: { wingsWaitOnMenus($0) }),
              let geometry = displays[id]?.model.geometry else { return }
        axPromptShown = true
        deps.accessibilityPrompt.present(on: geometry, allow: { [weak self] in
            guard let self, self.isRunning else { return }
            self.axPromptShown = false
            self.context.settings.set(.islandAccessibilityAsked, true)   // answered
            self.deps.system.requestAccessibility()
        }, notNow: { [weak self] in
            guard let self else { return }
            self.axPromptShown = false
            self.context.settings.set(.islandAccessibilityAsked, true)   // answered
        })
    }

    /// The closed Island on this display would show wings were the menus readable, and is held
    /// back only because they are not.
    private func wingsWaitOnMenus(_ id: UInt32) -> Bool {
        guard isVisible(id), !barHidden(id), let model = displays[id]?.model, model.geometry.notch != nil,
              content.wingContent != nil, collapsedMode(id, model: model) == .closed else { return false }
        return collapsedMode(id, model: model, menusReadable: true) != .closed
    }

    private func dismissAccessibilityPrompt() {
        guard axPromptShown else { return }
        axPromptShown = false
        deps.accessibilityPrompt.dismiss()
    }

    /// Some display shows a shape whose width the menu bar's spans decide, so a fresh window list
    /// can change it: on a notched display whose menu bar shows, the bar, the card, or wings (a
    /// live activity's or the idle readout's, both capped by status items and privacy indicators),
    /// or the closed notch while there is a face to show beside it (an indicator or item may have
    /// left no room, and it can go away without an event). Not the strip under the notch, the
    /// pill, or a hidden bar (full screen, auto-hide: its spans are not re-read).
    private var widthFollowsSpans: Bool {
        !isSuspended && displayOrder.contains { id in
            guard isVisible(id), !barHidden(id), let entry = displays[id], entry.model.geometry.notch != nil else {
                return false
            }
            switch entry.model.mode {
            case .bezel, .expanded, .wings: return true
            case .closed: return content.wingContent != nil && menusLeaveRoom(id)
            case .below: return false
            }
        }
    }

    /// The menu titles alone leave room for wings on this display: they were read and end clear
    /// of the notch on both sides. Otherwise the menus force the bare notch, and nothing the
    /// status items do can change that, so nothing is rechecked.
    private func menusLeaveRoom(_ id: UInt32) -> Bool {
        guard axTrusted == true, let geometry = displays[id]?.model.geometry, menuTitles != nil,
              let spans = menuSpans(geometry) else { return false }
        let minimum = IslandPlanner.liveWingMinimum
        return (IslandPlanner.room(spans.left) ?? 0) >= minimum && (IslandPlanner.room(spans.right) ?? .greatestFiniteMagnitude) >= minimum
    }

    /// While `widthFollowsSpans`, the fallback for what comes without any event qalm sees (screen
    /// recording's or location's indicator): when no read has happened for the current step of
    /// `liveRecheckBackoff`, one more off-main read of the shared window list (`.windowsChanged`
    /// brings a change back), so both sides shrink equally. A read on an event pushes it back.
    /// While re-reads keep finding the same spans the wait grows (2, 4, 8, then 15 s, capped), so a
    /// shape that stays out for hours (charging) is not read every 2 s; an app switch, a display
    /// change, a change in the activities shown, or spans that changed start again at 2 s. Stops as
    /// soon as nothing depends on the spans.
    private func syncLiveRecheck() {
        guard isRunning, widthFollowsSpans else {
            liveRecheck = nil
            liveRecheckStep = 0
            liveRecheckRestart = false
            return
        }
        if liveRecheckRestart {
            liveRecheckRestart = false
            liveRecheck = nil
        }
        guard liveRecheck == nil else { return }
        let backoff = Self.liveRecheckBackoff
        let interval = backoff[min(liveRecheckStep, backoff.count - 1)]
        let wait = max(0.05, interval - deps.clock().timeIntervalSince(lastSpansRead))
        liveRecheck = deps.scheduler.schedule(after: wait) { [weak self] in
            guard let self else { return }
            self.liveRecheck = nil
            guard self.isRunning, !self.isSuspended else { return }
            if self.deps.clock().timeIntervalSince(self.lastSpansRead) >= interval - 0.001 {
                let before = self.spans
                self.refreshSpans()
                // A different result has reset the backoff (`spans`); the same one moves it on.
                if self.spans != before { return self.render() }
                self.liveRecheckStep = min(self.liveRecheckStep + 1, backoff.count - 1)
                self.liveRecheckRestart = false
            }
            self.syncLiveRecheck()
        }
    }

    /// The re-check's waits while nothing changes: `liveRecheckInterval` (2 s), doubling, capped at 15 s.
    static let liveRecheckBackoff: [Double] = [IslandConstants.liveRecheckInterval, 4, 8, 15]

    /// Something the spans may follow changed: the next re-check is `liveRecheckInterval` after
    /// the last read again (re-armed on the next `syncLiveRecheck`).
    private func resetLiveRecheckBackoff() {
        liveRecheckStep = 0
        liveRecheckRestart = true
    }

    /// The re-check's current wait (tests).
    var liveRecheckWait: Double? {
        liveRecheck == nil ? nil : Self.liveRecheckBackoff[min(liveRecheckStep, Self.liveRecheckBackoff.count - 1)]
    }

    /// Music plays (the primary, a badge or a tray row) for an app with its own process: the
    /// meter keeps its tap for it, and its waveform ticks only while the music face is the primary
    /// on a visible Island. No music: the meter stops after its grace period. Visible: some display
    /// draws the Island open or in wings now. Called on every render and on suspend.
    private func syncMeter() {
        let visible = !isSuspended && displayOrder.contains { id in
            isVisible(id) && displays[id].map { !$0.model.mode.isClosed } == true
        }
        // The music adapters read nothing while the Island cannot be seen (hidden, locked, asleep,
        // screen saver); shown again, they follow the player afresh.
        content.nowPlaying?.setSurfaceVisible(visible)
        // The system's Now Playing stream ends while locked or asleep, and starts again on wake.
        content.nowPlaying?.setSuspended(isSuspended)
        guard let meter else { return }
        // The meter follows the music that plays, shown or not: a transient face on top, a
        // full-screen Space, a hidden Island, lock or sleep only pause the waveform, so a key
        // press or an unlock never rebuilds the tap.
        let presentation = content.presentation
        let music = ([presentation.primary].compactMap { $0 } + presentation.badges + presentation.trayRows)
            .first { $0.activity.kind == .nowPlaying }
        let bundleID = music.flatMap { IslandMediaSource.bundleID(fromActivityID: $0.id) }
        if let bundleID {
            meter.start(for: AudioPlayerTarget(bundleID: bundleID))
        } else {
            meter.stop()
        }
        meter.setIslandVisible(visible && bundleID != nil && music?.id == presentation.primary?.id)
    }

    /// The mode of one display's shape: expanded while open; wings (or, for a live activity only,
    /// the strip under the notch) for the primary or the idle readout; otherwise exactly the notch.
    private func layout(_ id: UInt32) {
        guard let entry = displays[id] else { return }
        let model = entry.model
        var mode = plannedMode(id, entry: entry)
        // Every change of the Island's shape re-reads the status items first (once per render), so
        // an indicator or item that came since the last read is never grown over.
        if mode != model.mode, !mode.isClosed, !spansReadThisRender, !isSuspended,
           deps.clock().timeIntervalSince(lastSpansRead) > IslandConstants.spansReadInterval {
            refreshSpans()
            mode = plannedMode(id, entry: entry)
        }
        if model.mode != mode { model.mode = mode }

        let geometry = model.geometry
        // The pill shows only while something happens (or `island.pillWhenIdle`); the notch is always there.
        let shown = !geometry.usesPill || !mode.isClosed || context.settings.get(.islandPillWhenIdle)
        let visible = isVisible(id)
        // Only the clicked (pinned) card may take the keyboard and shows the ✕; never the hover
        // card, the bar or the wings.
        let closable = visible && shown && mode.isExpanded && entry.pointer.isExpanded && entry.pointer.isPinned
        if closable { closableCards.insert(id) } else { closableCards.remove(id) }
        entry.surface.apply(IslandSurfaceState(visible: visible, mode: mode, shown: shown,
                                               hideWhileSharing: context.settings.get(.islandHideWhileSharing),
                                               geometry: geometry, animated: !quietNextLayout, closable: closable))
    }

    // MARK: The clicked card's focus

    /// A pinned card came up: the app that was in front at the click is kept. It went: focus goes
    /// back to it, only if qalm itself became active since the click. The card's panel is
    /// non-activating (it takes the keyboard without activating qalm), so normally nothing is
    /// activated here; this puts focus back if anything did activate qalm.
    private func syncCardFocus() {
        if !closableCards.isEmpty {
            if cardFocus == nil { cardFocus = clickFocus ?? currentFocus() }
            clickFocus = nil
        } else if let record = cardFocus {
            cardFocus = nil
            restoreFocus(record)
        }
    }

    private func currentFocus() -> IslandFocusRecord {
        IslandFocusRecord(pid: deps.focus.frontmostOtherPID, ownWasActive: deps.focus.isOwnAppActive)
    }

    private func restoreFocus(_ record: IslandFocusRecord) {
        guard !isSuspended, !record.ownWasActive, deps.focus.isOwnAppActive, let pid = record.pid else { return }
        deps.focus.activate(pid: pid)
    }

    /// Esc, ⌘W or the ✕ on the clicked card (its own panel only; no event monitor).
    private func closeCard(_ id: UInt32) {
        displays[id]?.pointer.escape()
    }

    /// The mode one display's shape takes now (`layout` applies it).
    private func plannedMode(_ id: UInt32, entry: DisplayEntry) -> IslandMode {
        let model = entry.model
        let geometry = model.geometry
        // Full screen: wings only, never the open Island (no auto-open, and no stats dump under a
        // pointer resting at the top of a game or a video).
        // An urgent item opens there too, so it can be answered or dismissed.
        let urgentPrimary = content.presentation.primary?.rank.islandClass == .urgent
        let expanded = entry.pointer.isExpanded && !isSuspended && (!isFullScreen(id) || urgentPrimary)
        let collapsed = collapsedMode(id, model: model)
        // The bar along the bezel needs a notch, a menu bar that shows and room before the nearest
        // status item or privacy indicator (never covered); elsewhere a click opens the card,
        // whose band part keeps to a neck, and events keep the wings.
        let bezelAllowed = geometry.notch != nil && !barHidden(id) && bezelFits(id, event: false)
        entry.pointer.clickOpensCard = !bezelAllowed
        // Without the menus read (no Accessibility, a failed read) the bar stays out, but opening is
        // a deliberate, temporary overlay that closes on leave: hover opens the card as a click does.
        // Only the persistent wings obey never-cover.
        entry.pointer.hoverOpensCard = !bezelAllowed && geometry.notch != nil && !barHidden(id)
            && menuTitles == nil && !menuTracking
        // Hover opens the bar only where it has real room: the status items measured (unread menus,
        // no Accessibility, take the bar's default width rule), the bar above its floor, no menu open.
        entry.pointer.hoverMayOpen = bezelAllowed && !menuTracking && geometry.notch.map { notch in
            measuredSpans(id, geometry: geometry).right != nil
                && bezelPlan(id, geometry: geometry, notch: notch).side > IslandPlanner.liveWingMinimum
        } == true
        // The event bar may run over apps' items (never the system's or an indicator) for its 3 s.
        let autoBezel = isAutoBezelActive && content.wingContent != nil && !content.collapsedFaceIsIdle
            && geometry.notch != nil && !barHidden(id) && bezelFits(id, event: true)
            && (geometry.notch.map { bezelPlan(id, geometry: geometry, notch: $0, event: true).side
                    >= IslandConstants.bezelAutoMinimumSide } ?? false)
        if expanded {
            // The card is one width from the top of the screen down: its top edge runs flush along
            // the top of the screen, centered on the notch, so nothing floats; inside the menu bar
            // band it keeps to a neck when a status item or privacy indicator is nearer.
            // The height of the rows the view draws, from the same layout it draws them with (V4).
            // As wide as the bar it opens from, and never narrower than the default card.
            let side = geometry.notch.map { max(bezelPlan(id, geometry: geometry, notch: $0).side, geometry.expandedSide) }
            let layout = content.expandedLayout(topInset: geometry.expandedTopInset,
                                                shapeWidth: geometry.expandedShapeWidth(side: side), ear: geometry.expandedEar)
            let card = IslandMode.expanded(height: layout.height, side: side,
                                           neck: cardNeck(id, side: side ?? geometry.expandedSide))
            // The clicked card's ✕: where the menu bar band beside the notch has no room for it (the
            // pill, a neck too narrow), the content moves down to leave it a row of its own.
            guard entry.pointer.isPinned, isVisible(id),
                  let offset = IslandCardClose.placement(geometry: geometry, mode: card)?.contentOffset, offset > 0
            else { return card }
            return .expanded(height: layout.height + offset, side: side,
                             neck: cardNeck(id, side: side ?? geometry.expandedSide))
        }
        if !isSuspended, let notch = geometry.notch, (bezelAllowed && entry.pointer.isBezel) || autoBezel {
            return .bezel(bezelPlan(id, geometry: geometry, notch: notch, event: !entry.pointer.isBezel))
        }
        return collapsed
    }

    /// The hard room beside the notch on one display: the nearer of the two sides' room before a
    /// menu title, status item or indicator (`event`: the event bar's, which may run over apps'
    /// items). Nil: nothing to keep clear.
    private func hardRoom(_ id: UInt32, event: Bool) -> CGFloat? {
        guard let geometry = displays[id]?.model.geometry else { return nil }
        let span = measuredSpans(id, geometry: geometry, event: event)
        return [IslandPlanner.room(span.left), IslandPlanner.room(span.right)].compactMap { $0 }.min()
    }

    /// The bar along the bezel has at least `liveWingMinimum` each side before anything it must
    /// not cover.
    private func bezelFits(_ id: UInt32, event: Bool) -> Bool {
        (hardRoom(id, event: event) ?? .greatestFiniteMagnitude) >= IslandPlanner.liveWingMinimum
    }

    /// The card's reach inside the menu bar band when a status item or indicator is nearer than
    /// `side`; nil when the whole card fits.
    private func cardNeck(_ id: UInt32, side: CGFloat) -> CGFloat? {
        // Also with the bar hidden (full screen, auto-hide): it can slide in under the card, so
        // the last spans measured while it showed keep the neck.
        guard let room = hardRoom(id, event: false), room < side else { return nil }
        return max(0, room.rounded(.down))
    }

    /// The shape the closed Island takes on this display: wings (or, for a live activity only, the
    /// strip under the notch) for the primary or the idle readout; otherwise exactly the notch. The
    /// no-notch pill shows live activities only, never the idle readout (B7).
    private func collapsedMode(_ id: UInt32, model: IslandDisplayModel, menusReadable: Bool = false) -> IslandMode {
        guard var wanted = content.wingContent else { return .closed }
        let geometry = model.geometry
        guard geometry.notch != nil else { return content.collapsedFaceIsIdle ? .closed : .below(ear: 0) }
        // An auto-hidden bar: the idle Island is the bare notch (hoverable), never an idle face.
        if menuBarStates[id] == .autoHidden, content.collapsedFaceIsIdle { return .closed }
        let key = content.presentation.primary?.id ?? "idle"
        wanted.right = max(wanted.right, widestValue[key] ?? 0)
        wanted.compactRight = min(wanted.compactRight, wanted.right)
        widestValue[key] = wanted.right
        let primary = content.presentation.primary
        // A live activity on a shown bar: equal wings along the bezel, never under the notch.
        // Menu titles, status items and privacy indicators are never covered: they cap both
        // wings, and with under `liveWingMinimum` left the Island stays the notch (content on click).
        if !content.collapsedFaceIsIdle, !barHidden(id), primary?.rank.islandClass != .urgent {
            let span = measuredSpans(id, geometry: geometry, menusReadable: menusReadable)
            return IslandPlanner.liveWings(wanted, leftSpan: span.left, rightSpan: span.right)
        }
        let span = measuredSpans(id, geometry: geometry, menusReadable: menusReadable)
        // The strip under the notch only for what must be seen now: an urgent item or a timer.
        let allowsBelow = primary.map { $0.rank.islandClass == .urgent || $0.activity.kind == .timer } ?? false
        return IslandPlanner.collapsedMode(wanted, leftSpan: span.left, rightSpan: span.right,
                                           idle: content.collapsedFaceIsIdle, allowsBelow: allowsBelow)
    }

    /// The free menu bar spans beside the notch every shape keeps to: to the nearest menu title
    /// (`menuSpans`; unread menus count as reaching the notch), status item or indicator on each
    /// side; nil where nothing was seen to keep clear. The status items while the bar is hidden:
    /// the last measured while it showed (the bar slides back in over the Island).
    private func measuredSpans(_ id: UInt32, geometry: IslandGeometry, event: Bool = false,
                                    menusReadable: Bool = false) -> (left: CGFloat?, right: CGFloat?) {
        // No window list has landed yet: the status items are unknown, so nothing beside the
        // notch is free (the closed Island stays the bare notch until the read lands).
        if spans[id] == nil, !barHidden(id), !deps.system.windowListLoaded { return (0, 0) }
        let stored = spans[id] ?? Spans()
        // `menusReadable` plans as if Accessibility were granted and no title were in the way.
        let menus = menusReadable ? nil : menuSpans(geometry)
        return ([menus?.left, stored.statusLeft].compactMap { $0 }.min(),
                [menus?.right, event ? stored.eventRight : stored.right].compactMap { $0 }.min())
    }

    /// The bar along the bezel (and the card hanging from it): the one width rule on the measured spans.
    private func bezelPlan(_ id: UInt32, geometry: IslandGeometry, notch: CGRect, event: Bool = false) -> IslandBezel {
        let span = measuredSpans(id, geometry: geometry, event: event)
        return IslandPlanner.bezel(notch: notch, frame: geometry.frame, leftSpan: span.left, rightSpan: span.right)
    }

    private func barHidden(_ id: UInt32) -> Bool { (menuBarStates[id] ?? .shown) != .shown }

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
        for (id, entry) in displays where Self.sameDisplay(wanted[id], entry.model.screen) {
            // The same display with a new visible frame (Dock, menu bar) or main flag: update in
            // place; the surface reads the geometry live, nothing is torn down.
            guard let screen = wanted[id], screen != entry.model.screen else { continue }
            entry.model.screen = screen
            entry.model.geometry = IslandGeometry(screen: screen)
        }
        for (id, entry) in displays where !Self.sameDisplay(wanted[id], entry.model.screen) {
            entry.pointer.onChange = nil
            entry.pointer.reset()
            entry.surface.tearDown()
            displays.removeValue(forKey: id)
            spans.removeValue(forKey: id)
            menuBarStates.removeValue(forKey: id)
        }
        for screen in selected where displays[screen.id] == nil {
            let model = IslandDisplayModel(content: content, screen: screen)
            let pointer = IslandPointer(scheduler: deps.scheduler, expandOn: context.settings.get(.islandExpandOn))
            let id = screen.id
            pointer.onHoverChange = { [weak model] hovering in model?.hovered = hovering }
            pointer.onChange = { [weak self] expanded in
                if expanded { self?.refreshQuickActions() }
                self?.render()
            }
            let events = IslandSurfaceEvents(
                entered: { [weak self] in
                    self?.axOfferArmed = true     // the person is using the Island
                    self?.offerAccessibilityIfNeeded()
                    self?.refreshBeforeOpening(id, minimumInterval: IslandConstants.openReadInterval)
                    self?.displays[id]?.pointer.entered()
                },
                exited: { [weak self] in self?.displays[id]?.pointer.exited() },
                clicked: { [weak self] in
                    self?.recordClickFocus()
                    self?.clicked(id)
                },
                settledInside: { [weak self] in self?.displays[id]?.pointer.entered(intent: false) },
                moved: { [weak self] in self?.displays[id]?.pointer.moved(to: $0) },
                openDetails: { [weak self] in
                    self?.recordClickFocus()
                    self?.displays[id]?.pointer.openDetails()
                },
                escape: { [weak self] in self?.closeCard(id) },
                close: { [weak self] in self?.closeCard(id) })
            let surface = deps.surfaces.makeSurface(for: model, rendering: context.hud, events: events)
            displays[id] = DisplayEntry(model: model, surface: surface, pointer: pointer)
        }
        displayOrder = selected.map(\.id).filter { displays[$0] != nil }
    }

    /// The same display for the Island: its ID and frame. The visible frame (Dock, an auto-hidden
    /// menu bar), the notch reading and which display is main change without a rebuild.
    static func sameDisplay(_ a: IslandScreen?, _ b: IslandScreen) -> Bool {
        guard let a else { return false }
        return a.id == b.id && a.frame == b.frame && a.notch == b.notch
    }

    // MARK: Occupancy and full screen

    /// One window-list read (off the main thread, through the shared reader; this turn uses the
    /// last read and `.windowsChanged` brings a different one back): the spans from status items,
    /// full-screen covering windows; and, with `readMenu`, one Accessibility read of the frontmost
    /// app's menu titles. Nothing while locked or asleep: the Island is hidden, and unlocking
    /// reads everything again.
    private func refreshOccupancy(readMenu: Bool) {
        guard !isSuspended else { return }
        deps.system.refreshWindowList()
        applyWindowList()
        let front = deps.system.frontmostPID
        readFrontmostFullScreen(pid: front)
        if readMenu { readMenus(pid: front) }
    }

    /// Each display's menu bar state and spans from the last window list read.
    private func applyWindowList() {
        guard deps.system.windowListLoaded else { return }
        spansReadThisRender = true
        lastSpansRead = deps.clock()
        let windows = deps.system.windowList
        updateMenuBarStates(windows: windows)
        measureSpans(windows)
    }

    /// The spans from a fresh window list (status items only; no menu or full-screen read).
    private func refreshSpans() {
        guard displayOrder.contains(where: { !barHidden($0) }) else { return }
        deps.system.refreshWindowList()
        spansReadThisRender = true
        lastSpansRead = deps.clock()
        if deps.system.windowListLoaded { measureSpans(deps.system.windowList) }
    }

    /// The spans of each display whose bar shows; a hidden bar keeps the spans measured while it
    /// showed (its list has no status items).
    private func measureSpans(_ windows: [IslandWindowInfo]) {
        let height = deps.system.primaryScreenHeight
        let items = MenuBarOccupancy.statusItems(windows, primaryHeight: height)
        for id in displayOrder {
            guard let geometry = displays[id]?.model.geometry, geometry.notch != nil else { continue }
            // An auto-hidden bar is measured whenever it is on screen (revealed), so the shape
            // never relies on spans from before items were added.
            let revealed = menuBarStates[id] == .autoHidden && MenuBarPresence.barOnScreen(
                windows, displayCG: MenuBarOccupancy.cgRect(fromAppKit: geometry.frame, primaryHeight: height))
            guard !barHidden(id) || revealed else { continue }
            spans[id] = measure(geometry, items: items)
        }
    }

    /// One display's spans from the status items just read (the never-cover rules).
    private func measure(_ geometry: IslandGeometry, items: [IslandStatusItem]) -> Spans {
        guard let notch = geometry.notch else { return Spans() }
        let privacy = privacyActive
        let all = MenuBarOccupancy.neverCoverSpans(notch: notch, band: geometry.band, items: items,
                                                   coverThirdParty: false, privacyActive: privacy)
        let event = MenuBarOccupancy.neverCoverSpans(notch: notch, band: geometry.band, items: items,
                                                     coverThirdParty: true, privacyActive: privacy)
        return Spans(right: all.right, statusLeft: all.left, eventRight: event.right)
    }

    /// Reads the frontmost app's menu titles off the main thread (Accessibility, never a prompt).
    /// The read also reports whether Accessibility is granted.
    private func readMenus(pid: Int32?) {
        guard let pid else { return }
        menuReadGeneration += 1
        let generation = menuReadGeneration
        deps.system.readMenuTitles(pid: pid) { [weak self] read in
            guard let self, self.isRunning, generation == self.menuReadGeneration else { return }
            self.menuReadLanded(read, pid: pid)
        }
    }

    private func menuReadLanded(_ read: IslandMenuRead, pid: Int32) {
        let trusted = read != .untrusted
        var titles: IslandMenuTitles?
        if case .titles(let read) = read { titles = read }
        if let titles {
            if menuTitlesByPID.count >= 32 { menuTitlesByPID.removeAll() }   // stay bounded
            menuTitlesByPID[pid] = titles
        } else {
            menuTitlesByPID.removeValue(forKey: pid)
            if !trusted { menuTitlesByPID.removeAll() }
        }
        let trustChanged = trusted != axTrusted
        if trustChanged {
            let was = axTrusted
            axTrusted = trusted
            if trusted {
                dismissAccessibilityPrompt()
            } else if was == true {
                // Revoked: the safe rule, silently. Someone who had it and took it away is not asked.
                context.settings.set(.islandAccessibilityAsked, true)
            }
        }
        guard trustChanged || titles != menuTitles else { return }
        menuTitles = titles
        render()
    }

    /// Each display's menu bar state from one window list (the shared signal).
    private func updateMenuBarStates(windows: [IslandWindowInfo]) {
        let system = deps.system
        for id in displayOrder {
            guard let geometry = displays[id]?.model.geometry else { continue }
            let displayCG = MenuBarOccupancy.cgRect(fromAppKit: geometry.frame, primaryHeight: system.primaryScreenHeight)
            // Without separate Spaces only the primary display (at the origin) has a menu bar (N2).
            let hasMenuBar = system.screensHaveSeparateSpaces || geometry.frame.origin == .zero
            let state = MenuBarPresence.state(windows: windows, displayCG: displayCG, frontmostPID: system.frontmostPID,
                                              autoHides: system.menuBarAutoHides, hasMenuBar: hasMenuBar,
                                              focusedWindowFullScreen: frontmostFullScreen)
            // Entering full screen closes an open Island; an auto-hidden bar leaves it alone.
            if state == .fullScreen, menuBarStates[id] != .fullScreen { displays[id]?.pointer.reset() }
            menuBarStates[id] = state
        }
    }

    /// While the bar auto-hides, asks Accessibility whether the frontmost app's focused window is
    /// in full screen (a zoomed window fills the display too, N1). Off the main thread; when the
    /// answer changes the states are read again.
    private func readFrontmostFullScreen(pid: Int32?) {
        fullScreenReadGeneration += 1
        guard deps.system.menuBarAutoHides, let pid else {
            frontmostFullScreen = nil
            return
        }
        let generation = fullScreenReadGeneration
        deps.system.readFocusedWindowFullScreen(pid: pid) { [weak self] fullScreen in
            guard let self, self.isRunning, generation == self.fullScreenReadGeneration,
                  fullScreen != self.frontmostFullScreen else { return }
            self.frontmostFullScreen = fullScreen
            self.updateMenuBarStates(windows: self.deps.system.windowList)
            self.render()
        }
    }

    /// The free spans the frontmost app's menu titles leave beside this display's notch (nil
    /// without a notch). Unread titles count as reaching the notch (`MenuBarOccupancy.menuSpans`).
    private func menuSpans(_ geometry: IslandGeometry) -> (left: CGFloat, right: CGFloat?)? {
        guard let notch = geometry.notch else { return nil }
        return MenuBarOccupancy.menuSpans(notch: notch, titles: menuTitleRects(on: geometry))
    }

    /// The menu titles where they sit on this display (AppKit), nil when not read. The frontmost
    /// app's titles start at the same offset from every display's left edge, so titles read on
    /// another display are moved onto this one; titles on no known display count as not read.
    private func menuTitleRects(on geometry: IslandGeometry) -> [CGRect]? {
        guard let frames = menuTitles?.frames else { return nil }
        let height = deps.system.primaryScreenHeight
        let rects = frames.map { MenuBarOccupancy.appKitRect(fromCG: $0, primaryHeight: height) }
        guard let first = rects.first else { return [] }
        let probe = CGPoint(x: first.midX, y: first.midY)
        let source = geometry.frame.contains(probe) ? geometry.frame
            : deps.system.screens.map(\.frame).first(where: { $0.contains(probe) })
        guard let source else { return nil }
        return rects.map { $0.offsetBy(dx: geometry.frame.minX - source.minX, dy: 0) }
    }

    private func systemEvent(_ event: IslandSystemEvent) {
        guard isRunning else { return }
        switch event {
        case .screensChanged:
            occupancyRecheck = nil
            resetLiveRecheckBackoff()
            rebuildDisplays()
            refreshOccupancy(readMenu: true)
        case .menuTracking(let tracking):
            menuTracking = tracking
            // A menu was used: the app may have changed its menu bar (event-driven, no poll).
            if !tracking, !isSuspended { readMenus(pid: deps.system.frontmostPID) }
            menuTrackingReset = tracking ? deps.scheduler.schedule(after: IslandConstants.menuTrackingTimeout) { [weak self] in
                guard let self, self.isRunning else { return }
                self.menuTrackingReset = nil
                self.menuTracking = false
                self.render()
            } : nil
        case .accessibilityChanged:
            // A grant or revoke shows in the next menu read (the trust check runs off main). The
            // window watch is set up again too: it cannot be made without Accessibility.
            if !isSuspended {
                deps.system.watchFrontApp(pid: deps.system.frontmostPID)
                readMenus(pid: deps.system.frontmostPID)
            }
            return
        case .appTerminated(let pid):
            menuTitlesByPID.removeValue(forKey: pid)
            return
        case .frontWindowChanged:
            // The app's window changed without an activation: its menus may differ.
            if !isSuspended { readMenus(pid: deps.system.frontmostPID) }
            return
        case .appActivated:
            resetLiveRecheckBackoff()
            menuTracking = false
            menuTrackingReset = nil
            displays.values.forEach { $0.pointer.appActivated() }
            // Another app's menus: its cached titles are planned with provisionally (the read
            // below replaces them), else unread (nothing beside the notch) until it lands.
            menuTitles = deps.system.frontmostPID.flatMap { menuTitlesByPID[$0] }
            deps.system.watchFrontApp(pid: isSuspended ? nil : deps.system.frontmostPID)
            // The main display may have changed: `.main`, and the pill `.notch` falls back to
            // while no notched display is active, follow it (B20). Unchanged displays stay.
            rebuildDisplays()
            refreshOccupancy(readMenu: true)
            // Switching to a full-screen app animates as a Space change does (and the activation
            // may land after the Space change, which must not cancel its settle read, S3).
            scheduleOccupancyRecheck()
        case .spaceChanged:
            endAutoBezel()
            displays.values.forEach { $0.pointer.spaceChanged() }
            refreshOccupancy(readMenu: true)
            scheduleOccupancyRecheck()
        case .appsChanged:
            refreshOccupancy(readMenu: false)   // a pending settle read stays as it is
        case .statusItemsChanged:
            scheduleStatusItemsRemeasure()
            return
        case .windowsChanged:
            // A fresh off-main read landed: re-plan only if it changes what the Island may cover.
            let before = (spans, menuBarStates)
            applyWindowList()
            guard spans != before.0 || menuBarStates != before.1 else { return }
        }
        render()
    }

    /// The menu bar's status items changed outside any window event (the readout hid or came
    /// back): measure the spans again once things settle.
    func remeasureStatusItems() {
        guard isRunning else { return }
        scheduleStatusItemsRemeasure()
    }

    /// Re-arms the one-shot: a burst of status item moves or resizes is one window-list read.
    private func scheduleStatusItemsRemeasure() {
        guard !isSuspended else { return }
        statusItemsRemeasure = deps.scheduler.schedule(after: IslandConstants.statusItemsSettle) { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return }
            self.statusItemsRemeasure = nil
            self.refreshSpans()
            self.render()
        }
    }

    /// One more window-list read when a full-screen animation has settled; re-armed by the next
    /// Space change or activation, never repeating.
    private func scheduleOccupancyRecheck() {
        occupancyRecheck = deps.scheduler.schedule(after: IslandConstants.spaceSettle) { [weak self] in
            guard let self, self.isRunning else { return }
            self.occupancyRecheck = nil
            // The menus too: an app that has just come forward may still be building its menu bar.
            self.refreshOccupancy(readMenu: true)
            self.render()
        }
    }

    // MARK: Lock and sleep

    private func powerChanged() {
        guard isRunning else { return }
        let lowPower = context.power.isLowPowerMode
        if let last = lastLowPower, last != lowPower, !context.power.isScreenAsleepOrLocked {
            // A brief peek in the new color (yellow on, back to green or white off).
            context.activities.post(Activity(
                id: "power.lowPower", kind: .power, lifetime: .transient(seconds: IslandConstants.lowPowerSeconds),
                glyph: ActivityGlyph(symbol: "leaf.fill", tint: lowPower ? .caution : .primary),
                readout: .text(lowPower ? "On" : "Off"), title: lowPower ? "Low Power Mode on" : "Low Power Mode off"))
        }
        lastLowPower = lowPower
        refreshBattery(rerender: true)
        let locked = context.power.isScreenAsleepOrLocked
        if locked, !isSuspended {
            isSuspended = true
            arbiter.discardTransients()
            deadlineToken = nil
            deadline = nil
            endAutoBezel()
            dismissAccessibilityPrompt()    // unanswered: it is offered again when wings wait on the menus
            deps.system.watchFrontApp(pid: nil)
            occupancyRecheck = nil
            statusItemsRemeasure = nil
            liveRecheck = nil
            liveRecheckStep = 0
            indicatorRemeasure = nil
            closableCards.removeAll()
            cardFocus = nil         // locked: nothing is activated
            clickFocus = nil
            glyphTokens.removeAll()
            batteryTokens.removeAll()
            batteryDetailTokens.removeAll()
            for entry in displays.values {
                entry.pointer.reset()
                entry.model.mode = .closed
                entry.surface.apply(IslandSurfaceState(visible: false, mode: .closed, shown: false,
                                                       hideWhileSharing: context.settings.get(.islandHideWhileSharing),
                                                       geometry: entry.model.geometry))
            }
            content.presentation = arbiter.presentation()
            syncReadoutHost()
            syncMeter()
        } else if !locked, isSuspended {
            isSuspended = false
            // What was showing before comes back as it was: the first layout after this has no
            // grow and no entrance (an unchanged state never replays its animation).
            quietNextLayout = true
            // Rebuild from the bus: ongoing activities only (transients were discarded).
            arbiter.reset()
            let now = deps.clock()
            for activity in context.activities.current where activity.lifetime == .ongoing {
                arbiter.post(activity, now: now)
            }
            // Only notices the bus still holds: their actions must still work.
            let kept = Set(noticesWhileSuspended.map(\.id))
            for notice in context.activities.current where kept.contains(notice.id) { arbiter.post(notice, now: now) }
            noticesWhileSuspended.removeAll()
            updateGlyphSubscriptions()
            updateBatterySubscriptions()
            rebuildDisplays()
            refreshOccupancy(readMenu: true)
            deps.system.watchFrontApp(pid: deps.system.frontmostPID)
            render()
        }
    }

    #if QALM_ISLAND_DEMO
    /// On-device check only, compiled in with `-DQALM_ISLAND_DEMO` (never in a release or CI
    /// build): `dev.qalm.islandDemo` distributed notifications with object "plug", "unplug",
    /// "play <bundle id>" or "stop" drive the power and media sources as their sensors would.
    private func installDemoHook() {
        demoToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.qalm.islandDemo"), object: nil, queue: .main) { [weak self] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.sources.demo(command) }
        }
    }
    #endif

    // MARK: Pinned metric and battery

    /// A metric pinned to the Island from Telemetry (`island.rightGlyph = .metric`) shows while
    /// idle, at `ambient` (6.5). The built-in idle glyphs (battery ring, core bars) are not drawn:
    /// while nothing happens the Island is exactly the notch and subscribes to nothing for it.
    private func updateGlyphSubscriptions() {
        glyphTokens.removeAll()
        guard isRunning, !isSuspended else { return }
        let hub = context.sensors
        let glyph = IslandPinning.effective(context.settings.get(.islandRightGlyph), allowed: deps.pinnableMetrics)
        guard let metric = glyph.metric, hub.descriptor(metric) != nil else {
            content.pinnedMetric = nil
            return
        }
        refreshPinnedMetric(metric, rerender: false)
        glyphTokens.append(hub.subscribe([metric], demand: .ambient) { [weak self] _ in
            self?.refreshPinnedMetric(metric, rerender: true)
        })
    }

    /// Formats the pinned metric as the readout does (compact, padded to the descriptor's width).
    /// Re-lays out only when the text's width may have changed.
    private func refreshPinnedMetric(_ id: MetricID, rerender: Bool) {
        let hub = context.sensors
        guard let descriptor = hub.descriptor(id) else { return }
        let next = Self.metricGlyph(descriptor: descriptor, value: hub.latest(id)?.value)
        guard next != content.pinnedMetric else { return }
        let widthMayChange = next.text.count != content.pinnedMetric?.text.count
        content.pinnedMetric = next
        if rerender, widthMayChange { render() }
    }

    static func metricGlyph(descriptor: MetricDescriptor, value: MetricValue?) -> IslandMetricGlyph {
        let id = descriptor.id
        let output = ReadoutFormatter.output(fields: [ReadoutPin(metric: id)], descriptors: [id: descriptor],
                                             values: value.map { [id: $0] } ?? [:], isCharging: false,
                                             compact: true, colorByState: true, level: .full)
        return IslandMetricGlyph(text: output.text, state: output.runs.last?.state ?? .normal)
    }

    /// The battery glyph's state, kept live: charge, charging and the power source are
    /// notification-driven leaves (`event`), time remaining and the adapter come with them
    /// (`passive`); nothing here starts a timer.
    private func updateBatterySubscriptions() {
        batteryTokens.removeAll()
        guard isRunning, !isSuspended else { return }
        let hub = context.sensors
        // Not filtered by the catalogue: before discovery it is empty, and the hub serves these
        // subscriptions once the metrics exist.
        let event: Set<MetricID> = [Self.powerSource, Self.batteryCharging]
        let passive: Set<MetricID> = [Self.batteryPercent, Self.timeRemaining, Self.adapterWatts]
        batteryTokens.append(hub.subscribe(event, demand: .event) { [weak self] _ in self?.refreshBattery(rerender: true) })
        batteryTokens.append(hub.subscribe(passive, demand: .passive) { [weak self] _ in self?.refreshBattery(rerender: true) })
        refreshBattery(rerender: false)
    }

    /// The live system draw (1 Hz) and cycles and health (60 s), only while an Island is open.
    private func updateBatteryDetails() {
        let open = !isSuspended && displays.values.contains { $0.pointer.isExpanded }
        guard open else {
            batteryDetailTokens.removeAll()
            return
        }
        guard batteryDetailTokens.isEmpty else { return }
        let hub = context.sensors
        let live: Set<MetricID> = [Self.systemLoad]
        let slow: Set<MetricID> = [Self.cycles, Self.health]
        batteryDetailTokens.append(hub.subscribe(live, demand: .live) { [weak self] _ in self?.refreshBattery(rerender: true) })
        batteryDetailTokens.append(hub.subscribe(slow, demand: .slow) { [weak self] _ in self?.refreshBattery(rerender: true) })
    }

    /// The battery as read now (pure reads of the hub's latest values and the power state).
    static func batteryState(hub: any SensorHubProviding, power: any PowerStateProviding, critical: Bool,
                             details: Bool) -> IslandBatteryState {
        func number(_ id: MetricID) -> Double? { SensorValues.number(hub.latest(id)?.value) }
        var state = IslandBatteryState()
        state.percent = SensorValues.percent(hub.latest(batteryPercent)?.value, unit: hub.descriptor(batteryPercent)?.unit)
        state.charging = SensorValues.flag(hub.latest(batteryCharging)?.value) ?? false
        state.onAC = SensorValues.isExternalPower(hub.latest(powerSource)?.value) ?? (power.source == .ac)
        state.lowPowerMode = power.isLowPowerMode
        state.critical = critical
        switch SensorValues.timeRemaining(hub.latest(timeRemaining), chargingReading: hub.latest(batteryCharging)) {
        case .known(let seconds): state.timeRemaining = seconds
        case .estimating: state.timeEstimating = true
        case .unknown: break
        }
        state.adapterWatts = number(adapterWatts)
        if details {
            state.systemWatts = number(systemLoad)
            state.cycles = number(cycles).map { Int($0.rounded()) }
            state.health = number(health)
        }
        return state
    }

    /// Updates the battery; re-lays out when the collapsed readout's width may have changed.
    private func refreshBattery(rerender: Bool) {
        guard isRunning else { return }
        let expanded = displays.values.contains { $0.pointer.isExpanded }
        let next = Self.batteryState(hub: context.sensors, power: context.power,
                                     critical: content.presentation.primary?.id == "power.critical", details: expanded)
        guard next != content.battery else { return }
        let before = content.battery
        content.battery = next
        let widthMayChange = before.percentText?.count != next.percentText?.count
            || before.timeText?.count != next.timeText?.count || before.detailLine != next.detailLine
        if rerender, widthMayChange { render() }
    }

    // MARK: Quick actions

    /// The keep-awake activity's id (`KeepAwakeController.activityID`): while it is posted, keep
    /// awake is on.
    static let keepAwakeActivityID = IslandContentModel.keepAwakeID

    /// The quick timer's name: the button and the timer it starts read the same.
    static let quickTimerTitle = "5-min timer"

    /// Registered verbs offered under the tray (only those that exist), plus Settings (B9): the
    /// timer says what it starts (and names the timer the same); keep awake is a toggle whose
    /// state is its fill (V5). Re-read while open, and only written when something changed.
    private func refreshQuickActions() {
        let verbs = context.verbs
        var actions: [IslandQuickAction] = []
        func verbAction(_ id: String, _ title: String, _ symbol: String, _ params: [String: VerbValue],
                        actionID: String? = nil, isOn: Bool? = nil) {
            guard verbs.verb(id) != nil else { return }
            actions.append(IslandQuickAction(id: actionID ?? id, title: title, symbol: symbol, isOn: isOn) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.context.verbs.run(id, params, context: VerbContext(initiator: .user))
                }
            })
        }
        verbAction("time.startTimer", Self.quickTimerTitle, "timer",
                   ["duration": .duration(seconds: IslandConstants.quickTimerSeconds), "name": .text(Self.quickTimerTitle)])
        let awake = context.activities.current.contains { $0.id == Self.keepAwakeActivityID }
        if awake, verbs.verb("control.keepAwakeOff") != nil {
            verbAction("control.keepAwakeOff", "Keep awake", "cup.and.saucer.fill", [:], actionID: "control.keepAwake",
                       isOn: true)
        } else if !awake {
            verbAction("control.keepAwake", "Keep awake", "cup.and.saucer", [:], isOn: false)
        }
        let navigator = context.navigator
        actions.append(IslandQuickAction(id: "island.settings", title: "Settings", symbol: "slider.horizontal.3") {
            navigator.openSettings(.island)
        })
        let key = { (list: [IslandQuickAction]) in
            list.map { "\($0.id)|\($0.title)|\($0.symbol ?? "")|\(String(describing: $0.isOn))" }
        }
        guard key(actions) != key(content.quickActions) else { return }
        content.quickActions = actions
    }
}

/// The app in front at a click on the Island, and whether qalm itself was active then.
struct IslandFocusRecord: Equatable {
    var pid: Int32?
    var ownWasActive: Bool
}

/// Reads who has focus and gives it back (the clicked card's Esc, ⌘W and ✕). Tests pass a fake.
@MainActor protocol IslandFocusRestoring: AnyObject {
    /// The frontmost app's process; nil when it is qalm itself (or none).
    var frontmostOtherPID: Int32? { get }
    /// qalm is the active app.
    var isOwnAppActive: Bool { get }
    /// Activates that app (only ever the one recorded at the click).
    func activate(pid: Int32)
}

@MainActor final class LiveIslandFocus: IslandFocusRestoring {
    var frontmostOtherPID: Int32? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current else { return nil }
        return app.processIdentifier
    }

    var isOwnAppActive: Bool { NSRunningApplication.current.isActive }

    func activate(pid: Int32) {
        NSRunningApplication(processIdentifier: pid)?.activate(from: .current, options: [])
    }
}
