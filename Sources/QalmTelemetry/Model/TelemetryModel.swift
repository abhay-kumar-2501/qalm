import Foundation
import Observation
import QalmCore

/// The state of the open dashboard: page, selection, filter, inspector, export, toasts. The views
/// read it; the keyboard and the window controller drive it. Everything that decides something is
/// a method on this type so it can be tested without a window.
@MainActor @Observable public final class TelemetryModel {
    public private(set) var page: TelemetryPage = .overview
    public private(set) var selection: MetricID? {
        didSet { if selection != oldValue { revealedText = nil } }
    }
    /// The unmasked value of the selected metric after "Reveal" (spec 4.5, `system.serial`).
    /// Shown in the inspector only; never copied, exported or kept. Cleared when the selection
    /// changes or the panel closes.
    public private(set) var revealedText: String?
    /// An on-demand read for the selection is running.
    public private(set) var onDemandBusy = false
    public var filter = ""
    public var inspectorVisible = true
    public var exportPresented = false
    public var exportOptions = SnapshotOptions()
    public private(set) var exportStatus: String?
    /// A short confirmation shown in the status line ("Copied +21.6 W").
    public private(set) var toast: String?
    /// Cards per row, reported by the page layout, for the reticle's up and down moves.
    public var columns = 3
    /// Bumped when the catalogue changes, so pages recompute what they list.
    public private(set) var catalogVersion = 0
    /// Bumped after every applied tick, for things that are not a metric (the clock).
    public private(set) var tick = 0

    public let sampler: TelemetrySampler
    public let network: NetworkTestModel
    public let advisor: ChargeTracker
    public let displayModes: any DisplayModeProviding
    public let spec: @MainActor () -> SpecCardData
    public var openSpecCard: @MainActor () -> Void = {}
    public var openSystemSettings: @MainActor () -> Void = {}
    public var openSensorSettings: @MainActor () -> Void = {}
    /// Set by the window controller: asks for a destination and writes the text there.
    public var save: @MainActor (_ text: String, _ suggestedName: String) -> Void = { _, _ in }
    public var close: @MainActor () -> Void = {}
    /// Set by the view: moves keyboard focus to the filter field.
    public var focusFilter: @MainActor () -> Void = {}

    /// "Tell me at 80%" (off by default) and its level, kept in settings.
    public var advisorNotify: Bool { didSet { settings.set(.advisorNotify, advisorNotify) } }
    public var advisorLevel: Int { didSet { settings.set(.advisorLevel, advisorLevel) } }
    /// Instruments or Table (⌘T), kept in `telemetry.viewMode` (spec 3.1, 4.15).
    public var viewMode: TelemetryViewMode { didSet { if viewMode != oldValue { settings.set(.telemetryViewMode, viewMode) } } }

    private let settings: any SettingsStoring
    private let pasteboard: any PasteboardWriting
    private let now: @MainActor () -> Date
    private let isOnBattery: @MainActor () -> Bool
    private let isLowPower: @MainActor () -> Bool
    @ObservationIgnored private var catalogToken: ObservationToken?
    @ObservationIgnored private var pinTokens: [ObservationToken] = []
    /// Bumped when either pin setting changes (here or in the Island's pane).
    private var pinVersion = 0
    @ObservationIgnored private var toastGeneration = 0

    public init(sampler: TelemetrySampler, network: NetworkTestModel, advisor: ChargeTracker,
                settings: any SettingsStoring, pasteboard: any PasteboardWriting, displayModes: any DisplayModeProviding = SystemDisplayModes(),
                spec: @escaping @MainActor () -> SpecCardData,
                now: @escaping @MainActor () -> Date = { Date() },
                isOnBattery: @escaping @MainActor () -> Bool = { false },
                isLowPower: @escaping @MainActor () -> Bool = { false }) {
        self.sampler = sampler
        self.network = network
        self.advisor = advisor
        self.settings = settings
        advisorNotify = settings.get(.advisorNotify)
        advisorLevel = settings.get(.advisorLevel)
        viewMode = settings.get(.telemetryViewMode)
        self.pasteboard = pasteboard
        self.displayModes = displayModes
        self.spec = spec
        self.now = now
        self.isOnBattery = isOnBattery
        self.isLowPower = isLowPower
        sampler.onTick = { [weak self] in self?.tick += 1 }
    }

    public var hub: any SensorHubProviding { sampler.hub }
    public var catalog: [MetricDescriptor] { _ = catalogVersion; return hub.catalog }
    public var isFrozen: Bool { sampler.isFrozen }
    public var isFiltering: Bool { !filter.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Lifecycle

    /// Opens the dashboard: subscribes to the current page.
    public func open() {
        catalogToken = hub.observeCatalog { [weak self] in
            guard let self else { return }
            self.catalogVersion += 1
            self.resubscribe()
        }
        pinTokens = [
            settings.observe(.readoutPinnedFields) { [weak self] _ in self?.pinVersion += 1 },
            settings.observe(.islandRightGlyph) { [weak self] _ in self?.pinVersion += 1 },
        ]
        resubscribe()
    }

    /// Esc: closes the export sheet first, then clears the filter, then closes the panel.
    public func escape() {
        if exportPresented { exportPresented = false }
        else if isFiltering { setFilter("") }
        else { close() }
    }

    /// Cancels every subscription: the panel is closed (spec 7.6).
    public func shutDown() {
        catalogToken?.cancel()
        catalogToken = nil
        pinTokens.forEach { $0.cancel() }
        pinTokens = []
        sampler.close()
        selection = nil
        revealedText = nil
        filter = ""
        exportPresented = false
    }

    // MARK: Pages and content

    /// The page's tiles: its sections without what the hero draws.
    public var sections: [PageSection] {
        PageContent.tileSections(page: page, catalog: catalog, filter: filter)
    }

    /// Everything selectable on screen, in reticle order: the hero's metrics, then the tiles.
    public var reticleIDs: [MetricID] {
        PageContent.reticleIDs(page: page, catalog: catalog, filter: filter)
    }

    /// Everything the page subscribes to (what it draws, including the hero's other-category metrics).
    public var subscribedIDs: [MetricID] {
        PageContent.ids(page: page, catalog: catalog, filter: filter)
    }

    /// The sidebar's glance metrics that exist, received passively (spec 3.2: no demand).
    public var glanceIDs: [MetricID] {
        let present = Set(catalog.map(\.id))
        return TelemetryPage.all.compactMap { TelemetryLayout.glanceIDs[$0] }.filter { present.contains($0) }
    }

    public func hasData(_ page: TelemetryPage) -> Bool {
        PageContent.hasData(page: page, catalog: catalog)
    }

    public func select(page: TelemetryPage) {
        guard page != self.page else { return }
        self.page = page
        selection = nil
        resubscribe()
    }

    /// ⌘1 to ⌘9: the first nine pages.
    public func selectPage(number: Int) {
        guard (1...TelemetryPage.all.count).contains(number), number <= 9 else { return }
        select(page: TelemetryPage.all[number - 1])
    }

    /// ⌘[ and ⌘]: step through all thirteen, wrapping.
    public func stepPage(_ delta: Int) {
        guard let index = TelemetryPage.all.firstIndex(of: page) else { return }
        let count = TelemetryPage.all.count
        select(page: TelemetryPage.all[((index + delta) % count + count) % count])
    }

    public func setFilter(_ text: String) {
        filter = text
        selection = nil
        resubscribe()
    }

    private func resubscribe() {
        var seen = Set<MetricID>()
        let visible = (reticleIDs + subscribedIDs).filter { seen.insert($0).inserted }
        sampler.show(visible: visible, passive: glanceIDs)
    }

    // MARK: Selection and the reticle

    public func moveReticle(_ direction: Reticle.Direction) {
        let ids = reticleIDs
        let current = selection.flatMap { ids.firstIndex(of: $0) }
        // A table is one column: up and down move one row.
        let columns = viewMode == .table ? 1 : columns
        guard let next = Reticle.move(from: current, count: ids.count, columns: columns, direction) else { return }
        selection = ids[next]
    }

    public func select(_ id: MetricID?) { selection = id }

    // MARK: View mode and navigation (spec 3.1, 4.15, 7)

    /// ⌘T: Instruments ⇄ Table. The selection is kept.
    public func toggleViewMode() { viewMode = viewMode.toggled }

    /// Selects `id`, switching to the page that lists it when the current page (or the filter's
    /// matches) does not, so the selection is always subscribed (the inspector's "Related").
    public func navigate(to id: MetricID) {
        if reticleIDs.contains(id) { selection = id; return }
        guard let descriptor = hub.descriptor(id) else { return }
        filter = ""
        let target = TelemetryPage.all.first { $0.category == descriptor.category } ?? page
        if target != page {
            page = target
        }
        resubscribe()
        selection = id
    }

    /// The inspector's "Show in table": Table mode with the selected row.
    public func showInTable() { viewMode = .table }

    /// The table's "Show in instruments": back to the instruments with `id` selected.
    public func showInInstruments(_ id: MetricID) {
        viewMode = .instruments
        navigate(to: id)
    }

    /// Return: focuses the inspector, showing it when it was collapsed.
    public func focusInspector() {
        if selection == nil { selection = reticleIDs.first }
        inspectorVisible = true
    }

    public func toggleInspector() { inspectorVisible.toggle() }

    public func toggleFreeze() {
        sampler.setFrozen(!sampler.isFrozen)
        tick += 1
    }

    /// The model the inspector shows: the selected metric's.
    public var selectedModel: MetricModel? { selection.flatMap { sampler.model(for: $0) } }

    // MARK: On-demand reads (spec 4.5)

    /// How the selected metric is read on request, or nil for an ordinary one.
    public var selectedOnDemand: OnDemandRead? { selection.flatMap { hub.onDemandRead($0) } }

    /// The inspector button's title for the selection's on-demand read.
    public var onDemandTitle: String? {
        guard let id = selection, let mode = selectedOnDemand else { return nil }
        switch mode {
        case .load: return "Load \(hub.descriptor(id)?.title.lowercased() ?? id.rawValue)"
        case .reveal: return revealedText == nil ? "Reveal" : "Hide"
        case .recorded: return id == "network.quality" ? "Run network test" : nil
        }
    }

    /// The inspector button: loads a slow metric, reveals (or hides again) a masked one, or runs
    /// the network test that records `network.quality`. Only ever on the user's click.
    public func runOnDemand() async {
        guard let id = selection, let mode = hub.onDemandRead(id), !onDemandBusy else { return }
        onDemandBusy = true
        defer { onDemandBusy = false }
        switch mode {
        case .load:
            let got = await hub.refresh([id])
            if got.isEmpty { showToast("Could not read \(hub.descriptor(id)?.title ?? id.rawValue)") }
        case .reveal:
            if revealedText != nil { revealedText = nil; return }
            let reading = await hub.reveal(id)
            guard selection == id else { return }
            if let reading, let descriptor = hub.descriptor(id) {
                revealedText = MetricPresentation.preciseText(reading, descriptor: descriptor)
            } else {
                showToast("Could not read \(hub.descriptor(id)?.title ?? id.rawValue)")
            }
        case .recorded:
            if id == "network.quality" { await network.start() }
        }
    }

    // MARK: Pins (spec 7.3, 8.1, 6.1)

    /// The selection can go in the menu bar readout or be an Island idle glyph (numbers only).
    public var canPinSelection: Bool {
        guard let id = selection, let d = hub.descriptor(id) else { return false }
        return TelemetryPins.canPin(d, latest: hub.latest(id))
    }

    public var selectionPinnedToReadout: Bool {
        _ = pinVersion
        guard let id = selection else { return false }
        return TelemetryPins.isPinnedToReadout(id, stored: settings.get(.readoutPinnedFields))
    }

    public var selectionPinnedToIsland: Bool {
        _ = pinVersion
        guard let id = selection else { return false }
        return TelemetryPins.isPinnedToIsland(id, right: settings.get(.islandRightGlyph))
    }

    /// "Pin to menu bar": adds the selection to the readout, or takes it out again.
    public func toggleReadoutPin() {
        guard canPinSelection, let id = selection else { return }
        let pinned = selectionPinnedToReadout
        settings.set(.readoutPinnedFields, TelemetryPins.togglingReadout(id, stored: settings.get(.readoutPinnedFields)))
        pinVersion += 1
        showToast(pinned ? "Removed from the menu bar readout" : "Pinned to the menu bar readout")
    }

    /// "Pin to Island": makes the selection the right idle glyph, or restores the default.
    public func toggleIslandPin() {
        guard canPinSelection, let id = selection else { return }
        let pinned = selectionPinnedToIsland
        settings.set(.islandRightGlyph, TelemetryPins.togglingIsland(id, right: settings.get(.islandRightGlyph)))
        pinVersion += 1
        showToast(pinned ? "Island glyph back to its default" : "Pinned as the Island's right glyph")
    }

    // MARK: Copy (spec 7.4, 7.7 item 4)

    /// ⌘C: puts exactly `value + thin space + unit` on the pasteboard, as the app's own write.
    @discardableResult public func copyFocusedValue() -> String? {
        guard let model = selectedModel, let reading = model.reading else { return nil }
        let text = MetricPresentation.copyText(reading, descriptor: model.descriptor)
        pasteboard.write(text: text)
        showToast("Copied \(text)")
        return text
    }

    /// ⌥⌘C: the reading as JSON.
    @discardableResult public func copyFocusedJSON() -> String? {
        guard let id = selection, let json = try? SnapshotService(hub: hub, now: now).readingJSON(id) else { return nil }
        pasteboard.write(text: json)
        showToast("Copied \(id.rawValue) as JSON")
        return json
    }

    func showToast(_ text: String) {
        toast = text
        toastGeneration += 1
        let generation = toastGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, self.toastGeneration == generation else { return }
            self.toast = nil
        }
    }

    // MARK: Export (spec 7.5)

    /// Builds the snapshot with fresh readings and copies it or hands it to the save panel.
    public func runExport(copy: Bool) async {
        let result = await SnapshotService(hub: hub, now: now).make(page: page, options: exportOptions)
        do {
            let text = try SnapshotRenderer.render(result, format: exportOptions.format)
            if copy {
                pasteboard.write(text: text)
                exportStatus = "Copied \(result.document.metrics.count) metrics"
                exportPresented = false
                showToast(exportStatus ?? "Copied")
            } else {
                save(text, SnapshotRenderer.fileName(format: exportOptions.format, date: now()))
                exportPresented = false
            }
        } catch {
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
    }

    /// The advisor card's lines for what the hub holds now.
    public var advice: [ChargeAdviceLine] {
        _ = tick
        return ChargeAdvisor.advise(advisor.facts())
    }

    // MARK: Header and footer

    public var hostCaption: String {
        _ = tick
        func text(_ id: MetricID) -> String? { sampler.model(for: id)?.reading?.value.text }
        let parts = [text("system.model"), text("system.chip"),
                     text("system.osVersion").map { v in text("system.build").map { "\(v) (\($0))" } ?? v }]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    public var uptimeCaption: String? {
        _ = tick
        guard let seconds = sampler.model(for: "system.uptime")?.reading?.value.number, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds)
        return String(format: "Up %dd %02d:%02d", total / 86_400, (total % 86_400) / 3600, (total % 3600) / 60)
    }

    public var clockCaption: String {
        _ = tick
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: now())
    }

    /// The header chip: the worst state of the status grid.
    public var systemState: MetricState {
        lamps.compactMap(\.level).max() ?? .normal
    }

    public var lamps: [AnnunciatorLamp] {
        _ = tick
        let hub = hub
        return AnnunciatorLamp.lamps(
            reading: { [sampler] id in sampler.model(for: id)?.reading },
            available: { hub.descriptor($0) != nil })
    }

    /// `14 probes · 1.0 Hz / 4.0 Hz · 212 metrics`-style context line.
    public var statusContext: String {
        _ = tick
        let load = hub.load
        let battery = isOnBattery(), lowPower = isLowPower()
        let live = MetricPresentation.rateLabel(demand: sampler.isCovered ? .ambient : .live, cap: .fast, onBattery: battery, lowPower: lowPower)
        let fast = MetricPresentation.rateLabel(demand: .fast, cap: .fast, onBattery: battery, lowPower: lowPower)
        var parts = ["\(load.runningProbes) probes"]
        parts.append(sampler.isCovered ? live : "\(live) / \(fast)")
        parts.append("\(catalog.count) metrics")
        if sampler.isFrozen { parts.append("Frozen") }
        return parts.joined(separator: " · ")
    }

    /// The footer's leading context (spec 3.4): host and uptime ahead of the status context.
    /// A toast replaces it while shown.
    public var footerContext: String {
        if let toast { return toast }
        return ([hostCaption, uptimeCaption ?? ""] + [statusContext]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Whether instruments may animate: not while frozen or covered (spec 2.4).
    public var instrumentsMayAnimate: Bool {
        _ = tick
        return !sampler.isFrozen && !sampler.isCovered
    }

    /// The RATE line of the inspector for a metric.
    public func rateLabel(for model: MetricModel) -> String {
        MetricPresentation.rateLabel(demand: sampler.demand(for: model.id), cap: model.descriptor.maxDemand,
                                     onBattery: isOnBattery(), lowPower: isLowPower())
    }

    /// The inspector's "Cap" line: the fastest rate the metric's probe allows right now.
    public func capLabel(for model: MetricModel) -> String {
        InspectorContent.capLine(model.descriptor, onBattery: isOnBattery(), lowPower: isLowPower())
    }

    /// Age of the reading in seconds.
    public func age(of model: MetricModel) -> TimeInterval? {
        _ = tick
        return model.reading.map { max(now().timeIntervalSince($0.date), 0) }
    }
}
