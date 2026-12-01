import AppKit
import QalmCore
import SwiftUI

/// The menu bar readout (spec section 8; telemetry spec 8): a second variable-length
/// `NSStatusItem` showing up to four fields as a row of cells drawn into one image
/// (`ReadoutCellLayout`, `ReadoutImage`), and a menu whose panel shows each field's trend.
///
/// Cost rules: no repeating timer and no event tap. Values arrive from the sensor hub at
/// `.ambient` demand (plus `battery.isCharging` at `.passive`); visibility is re-checked only on
/// screen-parameter changes, app activation and after the image's width changes, at most once a
/// second, through a one-shot. The 10 s hold before stepping up is one more one-shot.
///
/// Open point 2 (day-1 result): both the button window's `occlusionState` and its frame against
/// the notch tell whether macOS hid the item; `ReadoutVisibility` uses both.
@MainActor final class MenuBarReadoutController: NSObject, NSMenuDelegate {
    /// Full readout text while the ladder is at `.island`; nil when it leaves that level. The
    /// Island shows it in its right wing.
    var onIslandFallback: (@MainActor (String?) -> Void)?

    /// The full readout as the first row of the app's own menu while at `.island`, else empty.
    var fallbackMenuItems: [NSMenuItem] {
        guard let text = islandText else { return [] }
        let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        row.isEnabled = false
        row.toolTip = "Menu bar readout"
        return [row, .separator()]
    }

    private let context: AppContext
    private let scheduler: any OneShotScheduling
    private let now: () -> Date

    private var started = false
    private var statusItem: NSStatusItem?

    private var enabledToken: ObservationToken?
    private var settingTokens: [ObservationToken] = []
    private var readingsToken: ObservationToken?
    private var chargingToken: ObservationToken?
    private var coreMapToken: ObservationToken?
    private var appearanceObservation: NSKeyValueObservation?
    /// The menu's panel and its model exist only while the menu is open.
    private var panelItem: NSMenuItem?
    private var panelModel: ReadoutPanelModel?
    private var notificationObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var checkToken: ObservationToken?
    private var holdToken: ObservationToken?

    private var fields: [ReadoutPin] = []
    private var ladder = ReadoutLadder(fieldCount: 0)
    private var lastDisplay: Display?
    private var lastEvaluation: Date?
    private var islandText: String?

    /// What is on the button; the image is rebuilt only when this changes. Cells carry their
    /// quantised pictures (trend points, core bars), so an unchanged picture is not redrawn.
    struct Display: Equatable {
        var level: ReadoutLadder.Level
        var cells: [ReadoutCellSpec]
        var colorByState: Bool
        /// Tooltip text and ring step, only at the glyph and island levels.
        var tooltip: String?
        var ringStep: Int?
    }

    init(context: AppContext, scheduler: any OneShotScheduling = RunLoopScheduler()) {
        self.context = context
        self.scheduler = scheduler
        self.now = { Date() }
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
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.setAccessibilityLabel("Menu bar readout")
        item.button?.imagePosition = .imageOnly
        // A non-template image has its colours resolved for one appearance: redraw on a change.
        appearanceObservation = item.button?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.appearanceChanged() }
        }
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
        observeSystem()
        apply()
        scheduleCheck(settle: 1)   // the button window does not exist until the item has been laid out
    }

    private func deactivate() {
        let wasIsland = islandText != nil
        settingTokens.removeAll()
        readingsToken = nil
        chargingToken = nil
        coreMapToken = nil
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        panelModel?.stop()
        panelModel = nil
        panelItem = nil
        checkToken = nil
        holdToken = nil
        for entry in notificationObservers { entry.center.removeObserver(entry.token) }
        notificationObservers.removeAll()
        if let item = statusItem {
            item.menu = nil
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
        lastDisplay = nil
        lastEvaluation = nil
        islandText = nil
        ladder.reset(fieldCount: 0)
        if wasIsland { onIslandFallback?(nil) }
    }

    // MARK: Observation

    private func observeSettings() {
        let settings = context.settings
        settingTokens = [
            settings.observe(.readoutPinnedFields) { [weak self] _ in self?.fieldsMayHaveChanged() },
            settings.observe(.readoutCompact) { [weak self] _ in self?.apply(widthMayChange: true) },
            settings.observe(.readoutColorByState) { [weak self] _ in self?.apply(widthMayChange: true) },
            settings.observe(.readoutCellStyles) { [weak self] _ in self?.stylesChanged() },
            context.sensors.observeCatalog { [weak self] in self?.fieldsMayHaveChanged() },
        ]
    }

    private func observeSystem() {
        let screens = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let screenToken = screens.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(settle: 0.5) }
        }
        let activateToken = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(settle: 0) }
        }
        notificationObservers = [(screens, screenToken), (workspace, activateToken)]
    }

    /// The fields to show: the stored list (or the defaults) restricted to metrics the hub has.
    func reloadFields() {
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

    private func stylesChanged() {
        guard statusItem != nil else { return }
        resubscribe()
        apply(widthMayChange: true)
    }

    private var styles: [String: String] { context.settings.get(.readoutCellStyles) }

    /// One subscription for the fields (with charging substitutes and pair partners) at
    /// `.ambient` (never faster), `battery.isCharging` at `.passive`, and the core map at
    /// `.event` only while a `cores` cell needs it. Trends read the hub's history: no demand.
    private func resubscribe() {
        readingsToken = nil
        chargingToken = nil
        coreMapToken = nil
        let styles = styles
        let ids = ReadoutCellSource.ids(for: fields, styles: styles)
        let hub = context.sensors
        if !ids.isEmpty {
            readingsToken = hub.subscribe(ids, demand: .ambient) { [weak self] _ in self?.apply() }
        }
        chargingToken = hub.subscribe([ReadoutDefaults.isCharging], demand: .passive) { [weak self] _ in self?.apply() }
        if ReadoutCellSource.needsCoreMap(fields, styles: styles) {
            coreMapToken = hub.subscribe([ReadoutCellSource.coreMap], demand: .event) { [weak self] _ in self?.apply() }
        }
    }

    // MARK: Rendering

    private func output(level: ReadoutLadder.Level) -> ReadoutOutput {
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

    /// What the button shows for the current hub state and settings.
    func currentDisplay() -> Display {
        let level = ladder.level
        let colorByState = context.settings.get(.readoutColorByState)
        let showsRing = level == .glyph || level == .island
        let full = showsRing ? output(level: .full).text : nil
        let cells = showsRing ? [] : ReadoutCellSource.cells(
            hub: context.sensors, fields: fields, styles: styles, compact: context.settings.get(.readoutCompact),
            colorByState: colorByState, level: level, now: now())
        return Display(level: level, cells: cells, colorByState: colorByState,
                       tooltip: full, ringStep: showsRing ? ringStep() : nil)
    }

    /// Rebuilds the button image when the display changed.
    private func apply(widthMayChange: Bool = false) {
        guard let button = statusItem?.button else { return }
        let display = currentDisplay()
        let level = display.level

        if display != lastDisplay {
            let previous = lastDisplay
            lastDisplay = display
            button.title = ""
            button.imagePosition = .imageOnly
            if level == .glyph || level == .island {
                button.image = ReadoutRing.image(fraction: display.ringStep.map { Double($0) / 32 })
                button.toolTip = display.tooltip
            } else {
                button.image = ReadoutImage.image(display.cells, appearance: button.effectiveAppearance)
                button.toolTip = nil
            }
            button.setAccessibilityValue(spokenReadout())
            let widthChanged = previous.map {
                $0.level != level || ReadoutCellLayout.width(of: $0.cells) != ReadoutCellLayout.width(of: display.cells)
            } ?? true
            if widthChanged || widthMayChange { scheduleCheck(settle: 0.3) }
        }
        updateIslandState(level: level, fullText: display.tooltip)
    }

    /// The full readout in words, for the button's accessibility value.
    func spokenReadout() -> String {
        ReadoutFormatter.spoken(ReadoutCellSource.pieces(
            hub: context.sensors, fields: fields, compact: context.settings.get(.readoutCompact),
            colorByState: context.settings.get(.readoutColorByState), level: .full))
    }

    /// A non-template image carries colours resolved for the old appearance; a template image
    /// is tinted by the menu bar and needs nothing.
    private func appearanceChanged() {
        guard let button = statusItem?.button, let display = lastDisplay, !display.cells.isEmpty,
              !ReadoutImage.isTemplate(display.cells) else { return }
        button.image = ReadoutImage.image(display.cells, appearance: button.effectiveAppearance)
    }

    private func updateIslandState(level: ReadoutLadder.Level, fullText: String?) {
        if level == .island, let fullText {
            let entering = islandText == nil
            guard fullText != islandText else { return }
            islandText = fullText
            if entering { showFullNoticeOnce() }
            onIslandFallback?(fullText)
        } else if islandText != nil {
            islandText = nil
            onIslandFallback?(nil)
        }
    }

    private func showFullNoticeOnce() {
        guard !context.settings.get(.readoutFullNoticeShown) else { return }
        context.settings.set(.readoutFullNoticeShown, true)
        context.notices.show(Notice(
            id: "readout.full", title: "Menu bar full",
            message: "The menu bar is full, so the readout moved to the Island. Remove a menu bar item or pick fewer fields."))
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

    private func evaluateVisibility() {
        // With sensors off there is nothing to show, so there is nothing to fit.
        guard let button = statusItem?.button, !fields.isEmpty else { return }
        lastEvaluation = now()
        let window = button.window
        // A hidden item can report no screen; the menu bar screen is the first one.
        let screen = window?.screen ?? NSScreen.screens.first
        let hidden = ReadoutVisibility.isHidden(
            windowExists: window != nil,
            occlusionVisible: window?.occlusionState.contains(.visible) ?? false,
            frame: window?.frame ?? .zero,
            notch: screen.flatMap { ScreenGeometry.notch(of: $0) })
        let changed = ladder.observe(hidden: hidden, now: now())
        holdToken = nil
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

    /// Panel (its view is made when the menu opens), separator, "Open Telemetry", "Choose fields…".
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        panelItem = nil
        if !fields.isEmpty {
            let panel = NSMenuItem(title: "Readout", action: nil, keyEquivalent: "")
            menu.addItem(panel)
            panelItem = panel
            menu.addItem(.separator())
        }
        let telemetry = NSMenuItem(title: "Open Telemetry", action: #selector(openTelemetry), keyEquivalent: "")
        telemetry.target = self
        if let combo = context.hotkeys.state(of: "telemetry.dashboard").combo,
           let key = KeyCode.name(for: combo.keyCode), key.count == 1 {
            // Shown from the hotkey registry (the shortcut itself is global; nothing is hard-coded).
            telemetry.keyEquivalent = key.lowercased()
            var mask: NSEvent.ModifierFlags = []
            if combo.modifiers.contains(.command) { mask.insert(.command) }
            if combo.modifiers.contains(.option) { mask.insert(.option) }
            if combo.modifiers.contains(.control) { mask.insert(.control) }
            if combo.modifiers.contains(.shift) { mask.insert(.shift) }
            telemetry.keyEquivalentModifierMask = mask
        }
        menu.addItem(telemetry)
        let choose = NSMenuItem(title: "Choose fields…", action: #selector(chooseFields), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
    }

    /// Makes the panel and its one `.live` subscription.
    func menuWillOpen(_ menu: NSMenu) {
        guard let panelItem, panelModel == nil else { return }
        let model = ReadoutPanelModel(hub: context.sensors, fields: fields, clock: now)
        model.start()
        panelModel = model
        let view = NSHostingView(rootView: ReadoutPanelView(model: model) { [weak self, weak menu] _ in
            menu?.cancelTracking()
            self?.context.navigator.openTelemetryDashboard()   // no selection argument exists (open point 14.1)
        })
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        panelItem.view = view
    }

    /// Cancels the subscription and releases the panel.
    func menuDidClose(_ menu: NSMenu) {
        panelModel?.stop()
        panelModel = nil
        panelItem?.view = nil
    }

    /// The open panel's model (tests).
    var openPanel: ReadoutPanelModel? { panelModel }

    @objc private func openTelemetry() { context.navigator.openTelemetryDashboard() }
    @objc private func chooseFields() { context.navigator.openSettings(.island) }
}
