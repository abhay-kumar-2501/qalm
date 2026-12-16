import AppKit
import QalmCore
import SwiftUI

/// Observe (spec branch 1): the telemetry dashboard on ⌃⌥D, snapshot export, the display info
/// panel, the charge advisor, the network test and the spec card (spec 7, 10.6, 10.7, 10.9, 10.12).
///
/// Read-only apart from two user-initiated actions that run a measurement or write a file the
/// user chose: the network test (`networkQuality`) and export. Sampling happens only while the
/// dashboard is on screen; between openings the feature holds one `passive` subscription for the
/// charge advisor, which never starts or speeds up a sensor timer.
@MainActor public final class TelemetryFeature: FeatureModule {
    public static let id: FeatureID = .telemetry
    private let context: AppContext
    private let runner: any ProcessRunning
    private let pasteboard: any PasteboardWriting
    private let displayModes: any DisplayModeProviding

    private var windows: TelemetryWindowController?
    private var specCards: SpecCardController?
    private var network: NetworkTestModel?
    private var tracker: ChargeTracker?
    private var provider: TelemetryCommandProvider?

    public convenience init(context: AppContext) {
        self.init(context: context, runner: SystemProcessRunner(),
                  pasteboard: SystemPasteboardWriter(guard: context.pasteboardGuard),
                  displayModes: SystemDisplayModes())
    }

    init(context: AppContext, runner: any ProcessRunning, pasteboard: any PasteboardWriting,
         displayModes: any DisplayModeProviding) {
        self.context = context
        self.runner = runner
        self.pasteboard = pasteboard
        self.displayModes = displayModes
        context.hotkeys.declare(
            HotkeyDescriptor(id: "telemetry.dashboard", title: "Mac Stats dashboard", feature: .telemetry,
                             defaultCombo: KeyCombo(keyCode: KeyCode.d, modifiers: [.control, .option]))
        ) { [weak self] in self?.toggleDashboard() }
        context.hotkeys.declare(
            HotkeyDescriptor(id: "telemetry.networkTest", title: "Network test", feature: .telemetry, defaultCombo: nil)
        ) { [weak self] in self?.runNetworkTest() }
        context.hotkeys.declare(
            HotkeyDescriptor(id: "telemetry.specCard", title: "Spec card", feature: .telemetry, defaultCombo: nil)
        ) { [weak self] in self?.showSpecCard() }
    }

    // MARK: FeatureModule

    public func start() {
        guard windows == nil else { return }
        let context = self.context
        let hub: @MainActor () -> any SensorHubProviding = { context.sensors }
        let network = NetworkTestModel(runner: runner, hub: hub, confirm: context.confirm, activities: context.activities,
                                      notices: context.notices)
        let tracker = ChargeTracker(hub: hub, settings: context.settings, activities: context.activities,
                                    openBatterySettings: { Self.openBatterySettings() })
        let specCards = SpecCardController(context: context, pasteboard: pasteboard)
        let pasteboard = self.pasteboard
        let displayModes = self.displayModes
        let windows = TelemetryWindowController(context: context) {
            let sampler = TelemetrySampler(hub: hub)
            let model = TelemetryModel(
                sampler: sampler, network: network, advisor: tracker, settings: context.settings,
                pasteboard: pasteboard, displayModes: displayModes,
                spec: { SpecCardData.build(hub: context.sensors) },
                isOnBattery: { context.power.source == .battery },
                isLowPower: { context.power.isLowPowerMode })
            model.openSpecCard = { specCards.show(data: model.spec()) }
            model.openSystemSettings = { Self.openBatterySettings() }
            model.openSensorSettings = { context.navigator.openSettings(.sensors) }
            return model
        }
        self.network = network
        self.tracker = tracker
        self.specCards = specCards
        self.windows = windows
        tracker.start()
        registerVerbs()
        let provider = TelemetryCommandProvider(
            dashboard: { [weak self] in self?.windows?.show() },
            networkTest: { [weak self] in self?.runNetworkTest() },
            specCard: { [weak self] in self?.showSpecCard() })
        self.provider = provider
        context.commandBar.register(provider)
    }

    public func stop() {
        context.commandBar.unregister(providerID: TelemetryCommandProvider.providerID)
        provider = nil
        context.verbs.unregisterAll(for: .telemetry)
        network?.cancel()
        network = nil
        tracker?.stop()
        tracker = nil
        specCards?.hide()
        specCards = nil
        windows?.tearDown()
        windows = nil
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(TelemetrySettingsView(settings: context.settings))
    }

    public func menuItems() -> [NSMenuItem] {
        guard windows != nil else { return [] }
        return [
            ActionMenuItem(title: "Mac Stats", symbol: "gauge.with.dots.needle.67percent") { [weak self] in self?.windows?.show() },
            ActionMenuItem(title: "Network Test", symbol: "speedometer") { [weak self] in self?.runNetworkTest() },
            ActionMenuItem(title: "Spec Card", symbol: "rectangle.on.rectangle") { [weak self] in self?.showSpecCard() },
        ]
    }

    // MARK: Actions

    func toggleDashboard() { windows?.toggle() }

    /// Brings the dashboard up (the shell's `AppNavigating.openTelemetryDashboard`). False while
    /// the feature is off, so the caller can fall back to Settings > Telemetry.
    @discardableResult public func showDashboard() -> Bool {
        guard let windows else { return false }
        windows.show()
        return true
    }

    func runNetworkTest() {
        guard let network else { return }
        Task { @MainActor in await network.start() }
    }

    func showSpecCard() {
        specCards?.show(data: SpecCardData.build(hub: context.sensors))
    }

    /// System Settings > Battery (user-initiated; opens the pane, changes nothing).
    static func openBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Verbs (spec 3.7, 10)

    private func registerVerbs() {
        let verbs = context.verbs
        verbs.register(Verb(
            id: "telemetry.networkTest", title: "Run network test", feature: .telemetry,
            effect: .outward,
            describe: { _ in "Measure download, upload and responsiveness with networkQuality (about 15 seconds, uses data)." },
            run: { [weak self] _, _ in
                guard let network = self?.network else { return .failed("The telemetry feature is off.") }
                let before = network.results.first?.id
                await network.start()
                if let latest = network.latest, latest.id != before {
                    return .done("↓ \(Int(latest.downloadMbps.rounded())) Mbit/s, ↑ \(Int(latest.uploadMbps.rounded())) Mbit/s")
                }
                if case .failed(let message) = network.state { return .failed(message) }
                return .declined
            }))
        verbs.register(Verb(
            id: "telemetry.specCard", title: "Show spec card", feature: .telemetry, effect: .benign,
            describe: { _ in "Open the spec card preview with Copy and Save." },
            run: { [weak self] _, _ in
                guard let self, self.specCards != nil else { return .failed("The telemetry feature is off.") }
                self.showSpecCard()
                return .done(nil)
            }))
    }
}

/// An `NSMenuItem` that runs a closure.
@MainActor private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, symbol: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

/// Command bar entries (spec 10): `telemetry`, `net test`, `spec card`.
@MainActor final class TelemetryCommandProvider: CommandProvider {
    static let providerID = "telemetry"
    let id = TelemetryCommandProvider.providerID
    let feature: FeatureID = .telemetry

    private let dashboard: () -> Void
    private let networkTest: () -> Void
    private let specCard: () -> Void

    init(dashboard: @escaping () -> Void, networkTest: @escaping () -> Void, specCard: @escaping () -> Void) {
        self.dashboard = dashboard
        self.networkTest = networkTest
        self.specCard = specCard
    }

    struct Entry {
        var key: String
        var title: String
        var subtitle: String
        var symbol: String
        /// Words that also find it.
        var aliases: [String]
    }

    static let entries = [
        Entry(key: "dashboard", title: "Mac Stats", subtitle: "Battery, thermal, CPU, memory, network and more",
              symbol: "gauge.with.dots.needle.67percent", aliases: ["telemetry", "dashboard", "sensors", "stats"]),
        Entry(key: "net", title: "Network Test", subtitle: "Download, upload and responsiveness, about 15 seconds",
              symbol: "speedometer", aliases: ["net test", "network test", "speed test", "wifi"]),
        Entry(key: "spec", title: "Spec Card", subtitle: "A shareable card with this Mac's specs",
              symbol: "rectangle.on.rectangle", aliases: ["spec card", "specs", "about this mac"]),
    ]

    /// The score of the best of the title and aliases for `text`, or nil when none matches.
    static func score(_ entry: Entry, query text: String) -> Double? {
        ([entry.title] + entry.aliases).compactMap { FuzzyMatcher.score(query: text, candidate: $0)?.score }.max()
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        var items: [CommandItem] = []
        if !text.isEmpty {
            for entry in Self.entries {
                guard let score = Self.score(entry, query: text) else { continue }
                let action: () -> Void = switch entry.key {
                case "dashboard": dashboard
                case "net": networkTest
                default: specCard
                }
                items.append(CommandItem(
                    id: "telemetry:\(entry.key)", title: entry.title, subtitle: entry.subtitle,
                    icon: .symbol(entry.symbol), score: score * 0.9,
                    action: { ctx in
                        ctx.host.hide()
                        action()
                        return .dismiss
                    }))
            }
        }
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}

/// Settings > Telemetry (spec 11.1): the window level, background history and the charge
/// advisor's "Tell me at" level.
struct TelemetrySettingsView: View {
    var settings: any SettingsStoring
    @State private var level: TelemetryWindowLevel
    @State private var keepHistory: Bool
    @State private var notify: Bool
    @State private var notifyLevel: Int

    init(settings: any SettingsStoring) {
        self.settings = settings
        _level = State(initialValue: settings.get(.telemetryLevel))
        _keepHistory = State(initialValue: settings.get(.telemetryKeepHistory))
        _notify = State(initialValue: settings.get(.advisorNotify))
        _notifyLevel = State(initialValue: settings.get(.advisorLevel))
    }

    var body: some View {
        Form {
            Picker("Dashboard window", selection: Binding(get: { level }, set: { level = $0; settings.set(.telemetryLevel, $0) })) {
                Text("Floats above other windows").tag(TelemetryWindowLevel.floating)
                Text("Behaves like a normal window").tag(TelemetryWindowLevel.normal)
            }
            Section("History") {
                Toggle("Keep history in the background",
                       isOn: Binding(get: { keepHistory }, set: { keepHistory = $0; settings.set(.telemetryKeepHistory, $0) }))
                Text("Reads 16 core metrics every few seconds while the dashboard is closed, so it opens with 10 minutes of context. Kept in memory only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Charge advisor") {
                Toggle("Tell me when charging reaches a level", isOn: Binding(get: { notify }, set: { notify = $0; settings.set(.advisorNotify, $0) }))
                Stepper("Level: \(notifyLevel)%", value: Binding(get: { notifyLevel }, set: { notifyLevel = $0; settings.set(.advisorLevel, $0) }),
                        in: 50...100, step: 5)
                    .disabled(!notify)
                Text("The advisor only advises. qalm never limits charging.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
