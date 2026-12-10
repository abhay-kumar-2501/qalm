import AppKit
import QalmCore
import SwiftUI

/// The menu bar readout (spec section 8): a second variable-length `NSStatusItem` showing up to
/// four fields as one monospaced string.
///
/// Cost rules: no repeating timer and no event tap. Values arrive from the sensor hub at
/// `.ambient` demand (plus `battery.isCharging` at `.passive`); visibility is re-checked only on
/// screen-parameter changes, app activation and after the string's width changes, at most once a
/// second, through a one-shot. The 10 s hold before stepping up is one more one-shot.
///
/// Open point 2 (day-1 result): the button window's frame against the notch tells whether macOS
/// crowded the item out; an occluded item still in place, or the shared `MenuBarPresence` signal,
/// means the menu bar is hidden (full screen), which freezes the ladder (round 2 A).
@MainActor final class MenuBarReadoutController: NSObject, NSMenuDelegate {
    /// The readout as the Island shows it while the ladder is at `.island`: the full text (the
    /// wings, the menu row), and the text without the fields the Island's battery face already
    /// shows, for the expanded Island under that face (V7).
    struct IslandFallback: Equatable {
        var full: String
        var withoutBattery: String
    }

    /// The readout's Island text while the ladder is at `.island`; nil when it leaves that level.
    var onIslandFallback: (@MainActor (IslandFallback?) -> Void)?

    /// Metrics the Island's battery face shows (percent, time, adapter, draw, cycles, health).
    static let batteryFaceMetrics: Set<MetricID> = [IslandController.batteryPercent, IslandController.timeRemaining,
                                                     IslandController.adapterWatts, IslandController.systemLoad,
                                                     IslandController.cycles, IslandController.health]

    /// `fields` less those whose metric (or charging substitute) the battery face shows.
    static func withoutBatteryFields(_ fields: [ReadoutPin]) -> [ReadoutPin] {
        fields.filter { field in
            !batteryFaceMetrics.contains(field.metric)
                && !(field.chargingSubstitute.map { batteryFaceMetrics.contains($0) } ?? false)
        }
    }

    /// The full readout as the first row of the app's own menu while at `.island`, else empty.
    var fallbackMenuItems: [NSMenuItem] {
        guard islandText != nil || ladder.isPinnedToIsland else { return [] }
        var items: [NSMenuItem] = []
        if let text = islandText?.full, !text.isEmpty {
            let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            row.isEnabled = false
            row.toolTip = "Menu bar readout"
            items.append(row)
        }
        // With no menu bar item to click, the readout's own actions live here.
        let shortcut = Self.menuShortcut(for: context.hotkeys.state(of: Self.dashboardHotkey))
        let stats = NSMenuItem(title: "Open Mac Stats", action: #selector(openTelemetry), keyEquivalent: shortcut?.key ?? "")
        if let shortcut { stats.keyEquivalentModifierMask = shortcut.modifiers }
        stats.target = self
        let choose = NSMenuItem(title: "Choose Fields…", action: #selector(chooseFields), keyEquivalent: "")
        choose.target = self
        items += [stats, choose, .separator()]
        return items
    }

    private let context: AppContext
    private let scheduler: any OneShotScheduling
    private let now: () -> Date
    private let host: Host
    private var presence: any MenuBarPresenceReading { host.presence }

    /// The system the readout touches: the menu bar's status items, window-server presence,
    /// notification centers and displays. Live in the app; tests pass fakes.
    struct Host {
        var presence: any MenuBarPresenceReading
        var statusBar: NSStatusBar
        var screenCenter: NotificationCenter
        var workspaceCenter: NotificationCenter
        var screens: @MainActor () -> [ReadoutVisibility.Screen]

        @MainActor static func live() -> Host {
            Host(presence: LiveMenuBarPresence(), statusBar: .system, screenCenter: .default,
                 workspaceCenter: NSWorkspace.shared.notificationCenter, screens: {
                let separate = NSScreen.screensHaveSeparateSpaces
                return NSScreen.screens.filter { separate || $0.frame.origin == .zero }
                    .map { ReadoutVisibility.Screen(frame: $0.frame, notch: ScreenGeometry.notch(of: $0)) }
            })
        }
    }

    private var started = false
    private var statusItem: NSStatusItem?

    private var enabledToken: ObservationToken?
    private var settingTokens: [ObservationToken] = []
    private var readingsToken: ObservationToken?
    private var chargingToken: ObservationToken?
    private var notificationObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var checkToken: ObservationToken?
    private var holdToken: ObservationToken?

    private var fields: [ReadoutPin] = []
    private var ladder = ReadoutLadder(fieldCount: 0)
    private var lastDisplay: Display?
    private var lastEvaluation: Date?
    private var islandText: IslandFallback?
    private var placementTokens: [ObservationToken] = []

    /// Whether the readout lives in the Island by choice: the setting is on and the Island is
    /// shown. With the Island hidden the readout always returns to the menu bar.
    static func keepsReadoutInIsland(setting: Bool, islandVisible: Bool, canHost: Bool = true) -> Bool {
        setting && islandVisible && canHost
    }

    /// Whether the Island can show the readout now (a notch or the idle pill on the display with the
    /// active menu bar, not suspended or hidden). The Island feature keeps this current; while it
    /// is false the status item stays on the menu bar. Standalone, it is true.
    var islandCanHost = true {
        didSet { if islandCanHost != oldValue { placementMayHaveChanged() } }
    }

    /// True while the status item is hidden and the Island shows the readout.
    var isInIsland: Bool { ladder.isPinnedToIsland }
    /// The status item is on the menu bar.
    var isStatusItemShown: Bool { statusItem?.isVisible ?? false }
    /// Called after the status item hides or shows, so the Island measures the menu bar again.
    var onPlacementChanged: (@MainActor () -> Void)?

    /// What is on the button; the string is rebuilt only when this changes.
    private struct Display: Equatable {
        var level: ReadoutLadder.Level
        var runs: [ReadoutRun]
        var colorByState: Bool
        /// Tooltip text and ring step, only at the glyph and island levels.
        var tooltip: String?
        var ringStep: Int?
    }

    init(context: AppContext, scheduler: any OneShotScheduling = RunLoopScheduler(),
         host: Host? = nil) {
        self.context = context
        self.scheduler = scheduler
        self.now = { Date() }
        self.host = host ?? .live()
        super.init()
    }

    // MARK: Lifecycle

    /// Creates the status item when `island.readout.enabled` and subscribes. Safe to call twice.
    func start() {
        guard !started else { return }
        started = true
        enabledToken = context.settings.observe(.islandReadoutEnabled) { [weak self] on in
            guard let self, self.started else { return }
            if on { self.activate() } else { self.deactivate() }
        }
        if context.settings.get(.islandReadoutEnabled) { activate() }
    }

    /// Removes the status item and every subscription, observer and one-shot.
    func stop() {
        started = false
        enabledToken = nil
        deactivate()
    }

    /// The readout part of Settings > Island & Menu Bar.
    func makeSettingsSection() -> AnyView {
        AnyView(ReadoutSettingsSection(context: context))
    }

    // MARK: Activation

    private func activate() {
        guard statusItem == nil else { return }
        let item = host.statusBar.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.setAccessibilityLabel("Menu bar readout")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item

        reloadFields()
        ladder.reset(fieldCount: fields.count)
        lastDisplay = nil
        resubscribe()
        observeSettings()
        placementTokens = [
            context.settings.observe(.islandReadoutInIsland) { [weak self] _ in self?.placementMayHaveChanged() },
            context.settings.observe(.islandVisible) { [weak self] _ in self?.placementMayHaveChanged() },
        ]
        syncPlacement(notify: false)
        observeSystem()
        apply()
        scheduleCheck(settle: 1)   // the button window does not exist until the item has been laid out
    }

    private func deactivate() {
        let wasIsland = islandText != nil
        settingTokens.removeAll()
        placementTokens.removeAll()
        readingsToken = nil
        chargingToken = nil
        checkToken = nil
        holdToken = nil
        for entry in notificationObservers { entry.center.removeObserver(entry.token) }
        notificationObservers.removeAll()
        if let item = statusItem {
            item.isVisible = true   // leave no remembered "hidden" behind
            item.menu = nil
            host.statusBar.removeStatusItem(item)
        }
        statusItem = nil
        lastDisplay = nil
        lastEvaluation = nil
        islandText = nil
        ladder.pinToIsland(false, now: now())
        ladder.reset(fieldCount: 0)
        if wasIsland { onIslandFallback?(nil) }
    }

    // MARK: Placement

    private func placementMayHaveChanged() {
        guard statusItem != nil else { return }
        syncPlacement(notify: true)
    }

    /// Pins the ladder to the Island level and hides the status item, or releases both.
    private func syncPlacement(notify: Bool) {
        let wanted = Self.keepsReadoutInIsland(setting: context.settings.get(.islandReadoutInIsland),
                                               islandVisible: context.settings.get(.islandVisible),
                                               canHost: islandCanHost)
        // Always set: macOS remembers an item's visibility between launches, so a hidden item left
        // by an earlier run must not stay hidden.
        statusItem?.isVisible = !wanted
        guard wanted != ladder.isPinnedToIsland else { return }
        ladder.pinToIsland(wanted, now: now())
        holdToken = nil
        apply(widthMayChange: true)
        if !wanted { scheduleCheck(settle: 0.5) }   // back on the bar: is there room again?
        if notify { onPlacementChanged?() }
    }

    // MARK: Observation

    private func observeSettings() {
        let settings = context.settings
        settingTokens = [
            settings.observe(.readoutPinnedFields) { [weak self] _ in self?.fieldsMayHaveChanged() },
            settings.observe(.readoutCompact) { [weak self] _ in self?.apply(widthMayChange: true) },
            settings.observe(.readoutColorByState) { [weak self] _ in self?.apply() },
            context.sensors.observeCatalog { [weak self] in self?.fieldsMayHaveChanged() },
        ]
    }

    private func observeSystem() {
        let screens = host.screenCenter
        let workspace = host.workspaceCenter
        let screenToken = screens.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(settle: 0.5) }
        }
        let activateToken = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(settle: 0) }
        }
        // Leaving or entering a full-screen Space shows or hides the menu bar: re-check then.
        let spaceToken = workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(settle: 0.5) }
        }
        notificationObservers = [(screens, screenToken), (workspace, activateToken), (workspace, spaceToken)]
    }

    /// The fields to show: the stored list (or the defaults) restricted to metrics the hub has.
    private func reloadFields() {
        let hub = context.sensors
        let available = Set(hub.catalog.map(\.id))
        fields = ReadoutDefaults.effectiveFields(stored: context.settings.get(.readoutPinnedFields), available: available)
            .filter { hub.descriptor($0.metric) != nil }
    }

    private func fieldsMayHaveChanged() {
        guard statusItem != nil else { return }
        let before = fields
        reloadFields()
        guard fields != before else { return }
        ladder.reset(fieldCount: fields.count)
        holdToken = nil
        resubscribe()
        apply(widthMayChange: true)
    }

    /// One subscription for the fields at `.ambient` (never faster) and `battery.isCharging` at `.passive`.
    private func resubscribe() {
        readingsToken = nil
        chargingToken = nil
        var ids = Set<MetricID>()
        for field in fields {
            ids.insert(field.metric)
            if let substitute = field.chargingSubstitute { ids.insert(substitute) }
        }
        let hub = context.sensors
        if !ids.isEmpty {
            readingsToken = hub.subscribe(ids, demand: .ambient) { [weak self] _ in self?.apply() }
        }
        chargingToken = hub.subscribe([ReadoutDefaults.isCharging], demand: .passive) { [weak self] _ in self?.apply() }
    }

    // MARK: Rendering

    private func output(level: ReadoutLadder.Level, fields: [ReadoutPin]? = nil) -> ReadoutOutput {
        let fields = fields ?? self.fields
        let hub = context.sensors
        var descriptors: [MetricID: MetricDescriptor] = [:]
        var values: [MetricID: MetricValue] = [:]
        for field in fields {
            for id in [field.metric] + (field.chargingSubstitute.map { [$0] } ?? []) {
                descriptors[id] = hub.descriptor(id)
                values[id] = hub.latest(id)?.value
            }
        }
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        return ReadoutFormatter.output(fields: fields, descriptors: descriptors, values: values, isCharging: charging,
                                       compact: context.settings.get(.readoutCompact),
                                       colorByState: context.settings.get(.readoutColorByState), level: level)
    }

    /// Fraction of the first field's gauge, in 1/32 steps (so the ring is redrawn only when it visibly moves).
    private func ringStep() -> Int? {
        let hub = context.sensors
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        guard let field = fields.first else { return nil }
        let metric = (charging ? field.chargingSubstitute : nil) ?? field.metric
        guard let descriptor = hub.descriptor(metric) else { return nil }
        let value: Double?
        switch hub.latest(metric)?.value {
        case .number(let v): value = v
        case .vector(let v): value = v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        default: value = nil
        }
        return ReadoutRing.fraction(value: value, range: descriptor.range).map { Int(($0 * 32).rounded()) }
    }

    /// Rebuilds the button when a formatted field changed.
    private func apply(widthMayChange: Bool = false) {
        guard let button = statusItem?.button else { return }
        if ladder.isPinnedToIsland {
            // The item is hidden: no image or title to build, only the Island's text.
            lastDisplay = nil
            updateIslandState(level: .island, fullText: output(level: .full).text)
            return
        }
        let level = ladder.level
        let colorByState = context.settings.get(.readoutColorByState)
        let shown = output(level: level)
        let showsRing = level == .glyph || level == .island
        let full = showsRing ? output(level: .full).text : nil
        let display = Display(level: level, runs: shown.runs, colorByState: colorByState,
                              tooltip: full, ringStep: showsRing ? ringStep() : nil)

        if display != lastDisplay {
            let previous = lastDisplay
            lastDisplay = display
            if showsRing {
                button.attributedTitle = NSAttributedString()
                button.image = ReadoutRing.image(fraction: display.ringStep.map { Double($0) / 32 })
                button.imagePosition = .imageOnly
                button.toolTip = full
            } else {
                button.image = nil
                button.imagePosition = .noImage
                button.toolTip = nil
                button.attributedTitle = ReadoutStyle.attributedTitle(shown.runs, colorByState: colorByState)
            }
            let widthChanged = previous.map { $0.level != level || $0.runs.map(\.text).joined().count != shown.text.count } ?? true
            if widthChanged || widthMayChange { scheduleCheck(settle: 0.3) }
        }
        updateIslandState(level: level, fullText: full)
    }

    private func updateIslandState(level: ReadoutLadder.Level, fullText: String?) {
        if level == .island, let fullText {
            let entering = islandText == nil
            let without = Self.withoutBatteryFields(fields)
            let next = IslandFallback(full: fullText, withoutBattery: without.isEmpty ? "" : output(level: .full, fields: without).text)
            guard next != islandText else { return }
            islandText = next
            if entering { showFullNoticeOnce() }
            onIslandFallback?(next)
        } else if islandText != nil {
            islandText = nil
            onIslandFallback?(nil)
        }
    }

    private func showFullNoticeOnce() {
        // Only after the real crowding test: never while the menu bar is hidden (A3).
        guard !ladder.isFrozen, !ladder.isPinnedToIsland, !context.settings.get(.readoutFullNoticeShown) else { return }
        context.settings.set(.readoutFullNoticeShown, true)
        context.notices.show(Self.fullNotice { [weak self] in self?.context.navigator.openSettings(.island) })
    }

    /// "Menu bar full", with a way to act on it and a way to close it (A3).
    static func fullNotice(chooseFields: @escaping @MainActor @Sendable () -> Void) -> Notice {
        Notice(id: "readout.full", title: "Menu bar full",
               message: "The readout moved to the Island. Hide a menu bar icon or choose fewer fields.",
               symbol: "menubar.rectangle",
               actions: [
                   Notice.Action(id: "readout.full.choose", title: "Choose Fields…", role: .primary, run: chooseFields),
                   Notice.Action(id: "readout.full.ok", title: "OK", role: .cancel),
               ])
    }

    // MARK: Visibility

    /// Queues one visibility check: at most one per second, and not before `settle` seconds
    /// (the status window's frame updates a moment after the title changes).
    private func scheduleCheck(settle: TimeInterval) {
        guard statusItem != nil, checkToken == nil else { return }
        let sinceLast = lastEvaluation.map { now().timeIntervalSince($0) } ?? .infinity
        let delay = max(settle, 1 - sinceLast, 0)
        checkToken = scheduler.schedule(after: delay) { [weak self] in
            self?.checkToken = nil
            self?.evaluateVisibility()
        }
    }

    /// Reads the window list off the main thread (the shared reader), then checks on that read.
    private func evaluateVisibility() {
        // With sensors off there is nothing to show, so there is nothing to fit.
        guard statusItem?.button != nil, !fields.isEmpty, !ladder.isPinnedToIsland else { return }
        presence.refresh { [weak self] in self?.evaluateVisibilityNow() }
    }

    private func evaluateVisibilityNow() {
        guard let button = statusItem?.button, !fields.isEmpty, !ladder.isPinnedToIsland else { return }
        lastEvaluation = now()
        let window = button.window
        // The display whose menu bar holds the item, whichever it is (B1): with separate Spaces
        // every display has a menu bar (the item shows on the active one, maybe an external
        // display); without, only the primary one does. Its own notch and its own hidden-bar
        // signal decide; an item on no menu bar is crowded out.
        let screens = host.screens()
        let presence = self.presence
        let state = ReadoutVisibility.state(
            windowExists: window != nil,
            occlusionVisible: window?.occlusionState.contains(.visible) ?? false,
            frame: window?.frame ?? .zero,
            screens: screens,
            menuBarHidden: { presence.isMenuBarHidden(displayFrame: $0) })
        holdToken = nil
        let changed: Bool
        switch state {
        case .barHidden:
            // Hold still until the bar shows again (a Space change re-checks); nothing scheduled.
            if ladder.freeze(now: now()) { apply() }
            return
        case .crowded:
            ladder.thaw(now: now())
            changed = ladder.observe(hidden: true, now: now())
        case .visible:
            ladder.thaw(now: now())
            changed = ladder.observe(hidden: false, now: now())
        }
        let hidden = state == .crowded
        if changed {
            apply()   // a different width: apply schedules the re-check
        } else if !hidden, let next = ladder.nextStepUp {
            holdToken = scheduler.schedule(after: max(0, next.timeIntervalSince(now()))) { [weak self] in
                self?.holdToken = nil
                self?.evaluateVisibility()
            }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let hub = context.sensors
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        for field in fields {
            let metric = (charging ? field.chargingSubstitute : nil) ?? field.metric
            guard let descriptor = hub.descriptor(metric) ?? hub.descriptor(field.metric) else { continue }
            let value = hub.latest(descriptor.id).map { HUDFormat.reading($0.value, descriptor: descriptor) } ?? "--"
            let row = NSMenuItem(title: "\(descriptor.title) \(value)", action: nil, keyEquivalent: "")
            row.attributedTitle = Self.menuRow(title: descriptor.title, value: value)
            row.isEnabled = true   // plain text, not greyed
            menu.addItem(row)
        }
        if !fields.isEmpty { menu.addItem(.separator()) }
        // The shortcut as a real key equivalent drawn by the menu, from the current binding (none
        // when it is unbound), not typed into the title (E#8).
        let shortcut = Self.menuShortcut(for: context.hotkeys.state(of: Self.dashboardHotkey))
        let telemetry = NSMenuItem(title: "Open Mac Stats", action: #selector(openTelemetry),
                                   keyEquivalent: shortcut?.key ?? "")
        if let shortcut { telemetry.keyEquivalentModifierMask = shortcut.modifiers }
        telemetry.target = self
        menu.addItem(telemetry)
        let choose = NSMenuItem(title: "Choose Fields…", action: #selector(chooseFields), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
    }

    /// A reading as a menu row: the title left and the value right-aligned at one tab stop, in
    /// the menu's font with monospaced digits.
    static func menuRow(title: String, value: String, width: CGFloat = 220) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: width)]
        let font = NSFont.menuFont(ofSize: 0)
        let digits = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
        let row = NSMutableAttributedString(string: title + "\t", attributes: [.font: font, .paragraphStyle: paragraph])
        row.append(NSAttributedString(string: value, attributes: [.font: digits, .paragraphStyle: paragraph]))
        return row
    }

    /// The Telemetry dashboard's hotkey (declared by the Telemetry feature).
    static let dashboardHotkey: HotkeyID = "telemetry.dashboard"

    /// A menu key equivalent for a hotkey's state: only a bound single-character key (a letter or
    /// digit); anything else (unbound, a function or arrow key) shows none rather than a wrong one.
    static func menuShortcut(for state: HotkeyState) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard case .active(let combo) = state, let name = KeyCode.name(for: combo.keyCode), name.count == 1,
              let character = name.lowercased().first, character.isLetter || character.isNumber else { return nil }
        return (String(character), combo.modifiers.eventFlags)
    }

    @objc private func openTelemetry() { context.navigator.openTelemetryDashboard() }
    @objc private func chooseFields() { context.navigator.openSettings(.island) }
}
