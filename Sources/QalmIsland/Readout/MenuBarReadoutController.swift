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
    private var notificationObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var checkToken: ObservationToken?
    private var holdToken: ObservationToken?

    private var fields: [ReadoutField] = []
    private var ladder = ReadoutLadder(fieldCount: 0)
    private var lastDisplay: Display?
    private var lastEvaluation: Date?
    private var islandText: String?

    /// What is on the button; the string is rebuilt only when this changes.
    private struct Display: Equatable {
        var level: ReadoutLadder.Level
        var runs: [ReadoutRun]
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
        enabledToken = context.settings.observe(.readoutEnabled) { [weak self] on in
            guard let self, self.started else { return }
            if on { self.activate() } else { self.deactivate() }
        }
        if context.settings.get(.readoutEnabled) { activate() }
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
            settings.observe(.readoutFields) { [weak self] _ in self?.fieldsMayHaveChanged() },
            settings.observe(.readoutCompact) { [weak self] _ in self?.apply(widthMayChange: true) },
            settings.observe(.readoutColorByState) { [weak self] _ in self?.apply() },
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
    private func reloadFields() {
        let hub = context.sensors
        let available = Set(hub.catalog.map(\.id))
        fields = ReadoutDefaults.effectiveFields(stored: context.settings.get(.readoutFields), available: available)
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

    /// Rebuilds the button when a formatted field changed.
    private func apply(widthMayChange: Bool = false) {
        guard let button = statusItem?.button else { return }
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let hub = context.sensors
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        for field in fields {
            let metric = (charging ? field.chargingSubstitute : nil) ?? field.metric
            guard let descriptor = hub.descriptor(metric) ?? hub.descriptor(field.metric) else { continue }
            let value = hub.latest(descriptor.id).map { HUDFormat.reading($0.value, descriptor: descriptor) } ?? "--"
            let row = NSMenuItem(title: "\(descriptor.title) \(value)", action: nil, keyEquivalent: "")
            row.isEnabled = true   // plain text, not greyed
            menu.addItem(row)
        }
        if !fields.isEmpty { menu.addItem(.separator()) }
        // No Core route opens the dashboard window yet, so this opens the Telemetry settings pane.
        let telemetry = NSMenuItem(title: "Open Telemetry (⌃⌥D)", action: #selector(openTelemetry), keyEquivalent: "")
        telemetry.target = self
        menu.addItem(telemetry)
        let choose = NSMenuItem(title: "Choose fields…", action: #selector(chooseFields), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
    }

    @objc private func openTelemetry() { context.navigator.openSettings(.telemetry) }
    @objc private func chooseFields() { context.navigator.openSettings(.island) }
}
