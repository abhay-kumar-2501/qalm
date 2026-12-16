import AppKit
import QalmCore
import SwiftUI

public extension SettingKey where Value == Bool {
    /// System commands: lock, sleep, dark mode, empty Trash.
    static let controlSystemEnabled = SettingKey<Bool>("control.system.enabled", default: true)
    static let controlKeepAwakeEnabled = SettingKey<Bool>("control.keepAwake.enabled", default: true)
    /// Whether keep awake also keeps the screen on ("Keep the screen on too"). On by default:
    /// with it off only idle system sleep is held, which changes nothing a person can see on a Mac
    /// set never to sleep on power, while the screen still goes dark.
    static let controlKeepAwakeDisplay = SettingKey<Bool>("control.keepAwake.display", default: true)
    static let controlAudioEnabled = SettingKey<Bool>("control.audio.enabled", default: true)
    /// On only when open point 19 is verified (`DimmingFeature.isVerified`).
    static let controlDimEnabled = SettingKey<Bool>("control.dim.enabled", default: DimmingFeature.isVerified)
}

public extension SettingKey where Value == Int {
    /// Keep awake lets go on battery at or below this charge (percent).
    static let controlKeepAwakeBatteryFloor = SettingKey<Int>("control.keepAwake.batteryFloor", default: 15)
}

/// The sub-features of Control, each with its own switch.
enum ControlPart: String, CaseIterable, Sendable {
    case system, keepAwake, audio, dim

    var setting: SettingKey<Bool> {
        switch self {
        case .system: return .controlSystemEnabled
        case .keepAwake: return .controlKeepAwakeEnabled
        case .audio: return .controlAudioEnabled
        case .dim: return .controlDimEnabled
        }
    }
}

/// Everything Control touches outside itself. `live` builds the real ones (no side effects
/// until used); tests pass fakes, so no test can reach real audio, power assertions or gamma.
@MainActor struct ControlDependencies {
    var assertions: any PowerAssertionHolding
    var battery: any BatteryMonitoring
    var audio: any AudioSystem
    var gamma: any GammaControlling
    var scheduler: any OneShotScheduling
    var scripts: any ScriptRunning
    var processes: any ProcessLaunching
    var notifier: (any UserNotifying)?
    var now: @MainActor () -> Date
    var notificationCenter: NotificationCenter
    var workspaceCenter: NotificationCenter
    var systemSettleDelay: Duration = .milliseconds(200)
    var isDarkMode: @MainActor () -> Bool = systemIsDarkMode
    /// Builds the panel window; tests pass a fake so no window opens.
    var makePanel: @MainActor (ControlPanelModel) -> any ControlPanelPresenting = { ControlPanelController(model: $0) }
    /// Survives a crash: the mic gain to restore when qalm muted by gain.
    var micGainStore: any MicGainStoring = InMemoryMicGainStore()
    var statusSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static func live(_ context: AppContext) -> ControlDependencies {
        let settings = context.settings
        // Built at every launch, so a record an older build left in UserDefaults moves to
        // settings.json once and the old key is removed. A test process never reads real defaults.
        let gainStore = SettingsMicGainStore(settings: settings,
                                             flush: { (settings as? SettingsStore)?.flush() },
                                             legacyDefaults: RealDirectoryTrap.isTestProcess ? nil : UserDefaults.standard)
        return ControlDependencies(
            assertions: IOPMPowerAssertion(),
            battery: LiveBatteryMonitor(power: context.power),
            audio: CoreAudioSystem(),
            gamma: LiveGammaControl(),
            scheduler: LeewayScheduler(),
            scripts: AppleScriptRunner(),
            processes: ProcessLauncher(),
            notifier: nil,
            now: { Date() },
            notificationCenter: .default,
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            micGainStore: gainStore)
    }
}

/// Keep-awake, audio control, dimming and system commands (spec 0B branch 2).
@MainActor public final class ControlFeature: FeatureModule {
    public static let id: FeatureID = .control

    private let context: AppContext
    private let deps: ControlDependencies
    let system: SystemActions
    let keepAwake: KeepAwakeController
    let audio: AudioController
    let dimming: DimmingController
    private lazy var providers: [any CommandProvider] = makeProviders()
    private(set) var isRunning = false
    private var tokens: [ObservationToken] = []
    private var wakeToken: (any NSObjectProtocol)?
    private var micRecoveryToken: ObservationToken?
    let model = ControlSettingsModel()
    /// The control panel's model and window, built on first open and dropped on `stop()` or
    /// when every part is off.
    private(set) var panelModel: ControlPanelModel?
    private(set) var panelPresenter: (any ControlPanelPresenting)?

    public convenience init(context: AppContext) {
        self.init(context: context, dependencies: .live(context))
    }

    init(context: AppContext, dependencies deps: ControlDependencies) {
        self.context = context
        self.deps = deps
        system = SystemActions(permissions: context.permissions, confirm: context.confirm,
                               keystrokes: context.keystrokes, scripts: deps.scripts,
                               processes: deps.processes, notifier: deps.notifier,
                               // Information only ("The Trash is empty"): a quiet notice, never a
                               // modal that takes focus from the user's app.
                               inform: { title, message in
                                   context.notices.show(Notice(id: SystemActions.infoNoticeID, title: title,
                                                               message: message, symbol: "info.circle"))
                               },
                               settleDelay: deps.systemSettleDelay)
        let settings = context.settings
        keepAwake = KeepAwakeController(assertions: deps.assertions, battery: deps.battery,
                                        activities: context.activities, scheduler: deps.scheduler,
                                        now: deps.now,
                                        batteryFloor: { settings.get(.controlKeepAwakeBatteryFloor) })
        audio = AudioController(audio: deps.audio, activities: context.activities, gainStore: deps.micGainStore)
        dimming = DimmingController(gamma: deps.gamma, activities: context.activities,
                                    center: deps.notificationCenter, workspaceCenter: deps.workspaceCenter)
        keepAwake.onChange = { [weak self] in self?.keepAwakeChanged() }
        audio.onChange = { [weak self] in self?.audioChanged() }
        dimming.onChange = { [weak self] in self?.refreshModel() }
        // The panel follows the same `onChange` callbacks (forwarded from `refreshModel`): no
        // observer of its own.
        declareHotkeys()
    }

    // MARK: FeatureModule

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        for part in ControlPart.allCases {
            tokens.append(context.settings.observe(part.setting) { [weak self] enabled in
                self?.partSwitched(part, enabled: enabled)
            })
        }
        tokens.append(context.settings.observe(.controlKeepAwakeBatteryFloor) { [weak self] _ in
            self?.keepAwake.reevaluate()
        })
        tokens.append(context.settings.observe(.controlKeepAwakeDisplay) { [weak self] display in
            self?.applyKeepAwakeDisplay(display)
        })
        // Switching Sensors swaps `context.sensors`. Control is not restarted for it (that would
        // drop keep-awake, dimming and the mic mute mid-call); only its hub subscriptions move.
        // The shell's own observer, added at launch before any feature starts, swaps the hub
        // first, so this one sees the new hub.
        tokens.append(context.settings.observe(.featureEnabled(.sensors)) { [weak self] _ in
            self?.sensorHubChanged()
        })
        recoverMicGain()
        wakeToken = deps.workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepAwake.reevaluate() }
        }
        registerVerbs()
        refreshModel()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        tokens.forEach { $0.cancel() }
        tokens.removeAll()
        micRecoveryToken?.cancel()
        micRecoveryToken = nil
        if let wakeToken { deps.workspaceCenter.removeObserver(wakeToken) }
        wakeToken = nil
        context.verbs.unregisterAll(for: .control)
        tearDownPanel()
        release(.keepAwake)
        // The spec says quitting "offers to unmute". stop() runs synchronously during quit and
        // cannot wait for an answer, so qalm simply undoes its own mic mute here (C15).
        release(.audio)
        release(.dim)
        refreshModel()
    }

    public var commandProviders: [any CommandProvider] { providers }

    public func makeSettingsView() -> AnyView? {
        refreshModel()
        return AnyView(ControlSettingsView(settings: context.settings, model: model,
                                           keepAwakeOff: { [weak self] in self?.keepAwake.release(.user) },
                                           dimOff: { [weak self] in self?.dimming.off() }))
    }

    public func menuItems() -> [NSMenuItem] {
        guard isRunning else { return [] }
        var items: [NSMenuItem] = []
        if ControlPart.allCases.contains(where: isEnabled) {
            let panel = ClosureMenuItem(title: "Controls") { [weak self] in self?.showPanel(.nearMouse) }
            panel.image = NSImage(systemSymbolName: "switch.2", accessibilityDescription: nil)
            MenuShortcut.decorate(panel, hotkey: "control.panel", registry: context.hotkeys)
            items.append(panel)
        }
        if isEnabled(.keepAwake) {
            let item = ClosureMenuItem(title: keepAwakeMenuTitle) { [weak self] in self?.toggleKeepAwake() }
            item.image = NSImage(systemSymbolName: "cup.and.saucer", accessibilityDescription: nil)
            MenuShortcut.decorate(item, hotkey: "control.keepAwake", registry: context.hotkeys)
            item.state = keepAwake.isOn ? .on : .off
            items.append(item)
        }
        if isEnabled(.dim), DimmingFeature.isVerified, dimming.isDimmed {
            let item = ClosureMenuItem(title: "Turn Off Dimming") { [weak self] in self?.dimming.off() }
            item.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: nil)
            items.append(item)
        }
        return items
    }

    /// "Keep Awake", or "Keep Awake (until 17:00)" while a timed hold runs.
    var keepAwakeMenuTitle: String {
        guard case .on(_, let until?) = keepAwake.state else { return "Keep Awake" }
        return "Keep Awake (until \(until.formatted(date: .omitted, time: .shortened)))"
    }

    // MARK: Parts

    func isEnabled(_ part: ControlPart) -> Bool {
        if part == .dim && !DimmingFeature.isVerified { return false }
        return context.settings.get(part.setting)
    }

    private func partSwitched(_ part: ControlPart, enabled: Bool) {
        guard isRunning else { return }
        if !enabled { release(part) }
        registerVerbs()
        if !ControlPart.allCases.contains(where: isEnabled) {
            tearDownPanel()
        } else if let panelModel, panelModel.isOpen {
            // Modules come and go; the hub subscription follows the audio part.
            panelModel.close()
            panelModel.open()
        }
        refreshModel()
    }

    /// Undoes whatever the part holds: the assertion, qalm's mic mute, the gamma table.
    private func release(_ part: ControlPart) {
        switch part {
        case .system: break
        case .keepAwake: keepAwake.release(.stopped)
        case .audio: audio.restoreMic()
        case .dim: dimming.stop()
        }
    }

    private func makeProviders() -> [any CommandProvider] {
        let isOn: (ControlPart) -> @MainActor () -> Bool = { part in { [weak self] in self?.isEnabled(part) ?? false } }
        let settings = context.settings
        let context = context
        return [
            SystemProvider(actions: system, isEnabled: isOn(.system), isDarkMode: deps.isDarkMode),
            KeepAwakeProvider(controller: keepAwake,
                              displayByDefault: { settings.get(.controlKeepAwakeDisplay) },
                              isEnabled: isOn(.keepAwake), now: deps.now,
                              report: { [weak self] result in self?.reportKeepAwake(result) },
                              batteryFloor: { settings.get(.controlKeepAwakeBatteryFloor) }),
            AudioProvider(controller: audio, isEnabled: isOn(.audio), sensors: { context.sensors },
                          report: { [weak self] in self?.briefNotice("control.audio.failed", "Sound", $0) }),
            DimProvider(controller: dimming, isEnabled: isOn(.dim),
                        report: { [weak self] in self?.briefNotice("control.dim.failed", "Dimming", $0) }),
            ControlPanelProvider(isEnabled: { [weak self] part in self?.isEnabled(part) ?? false },
                                 open: { [weak self] part in self?.showPanel(.centered, part: part) }),
        ]
    }

    // MARK: Control panel (spec 5.1)

    /// Opens the panel (near the mouse from the hotkey, centred from the command bar). Absent
    /// while every part is off.
    func showPanel(_ placement: ControlPanelPlacement, part: ControlPart? = nil) {
        guard isRunning, ControlPart.allCases.contains(where: isEnabled) else { return }
        let model = panelModel ?? makePanelModel()
        let presenter = panelPresenter ?? deps.makePanel(model)
        if panelPresenter == nil {
            presenter.onClosed = { [weak model] in model?.close() }
            panelPresenter = presenter
        }
        model.open(part: part)
        presenter.show(placement)
    }

    /// The hotkey: opens near the mouse, or closes the panel when it is showing.
    func togglePanel() {
        if let panelPresenter, panelPresenter.isVisible {
            panelPresenter.close()
        } else {
            showPanel(.nearMouse)
        }
    }

    /// The panel's view of Control: the same controllers the verbs and rows use.
    func panelServices() -> ControlPanelServices {
        let context = context
        return ControlPanelServices(
            audio: audio, keepAwake: keepAwake, dimming: dimming, system: system, settings: context.settings,
            sensors: { context.sensors }, commandBar: context.commandBar,
            isEnabled: { [weak self] part in self?.isEnabled(part) ?? false },
            isDarkMode: deps.isDarkMode, now: deps.now, sleep: deps.statusSleep)
    }

    private func makePanelModel() -> ControlPanelModel {
        let model = ControlPanelModel(services: panelServices())
        model.onRequestClose = { [weak self] in self?.panelPresenter?.close() }
        model.onRequestDismiss = { [weak self] in self?.panelPresenter?.dismiss() }
        model.onHandOff = { [weak self] text in
            guard let self else { return }
            self.panelPresenter?.close()
            self.context.commandBar.show(prefill: text)
        }
        panelModel = model
        return model
    }

    /// Feature stopped or every part off: no window, no model, no subscription left.
    private func tearDownPanel() {
        panelPresenter?.tearDown()
        panelModel?.close()
        panelPresenter = nil
        panelModel = nil
    }

    // MARK: Hotkeys (declared in init; none has a default, spec 10)

    private func declareHotkeys() {
        let hotkeys: [(HotkeyID, String, @MainActor (ControlFeature) -> Void)] = [
            ("control.keepAwake", "Keep Awake on or off", { $0.toggleKeepAwake() }),
            ("control.micMute", "Mute or unmute the microphone", { $0.toggleMic() }),
            ("control.audioOutput", "Choose audio output", { $0.chooseOutput() }),
            ("control.dim", "Software dimming on or off", { $0.toggleDim() }),
            ("control.panel", "Control panel", { $0.togglePanel() }),
        ]
        for (id, title, action) in hotkeys {
            context.hotkeys.declare(HotkeyDescriptor(id: id, title: title, feature: .control, defaultCombo: nil)) { [weak self] in
                guard let self, self.isRunning else { return }
                action(self)
            }
        }
    }

    /// "Keep the display on too" changed while keep-awake is running: restart the hold with the
    /// new flag and the same end time, so the switch takes effect now, not at the next start.
    func applyKeepAwakeDisplay(_ display: Bool) {
        guard isEnabled(.keepAwake), case .on(let current, let until) = keepAwake.state, current != display else { return }
        // Toggled in the hold's last second: it is about to end anyway, so there is nothing to say.
        let result = keepAwake.start(display: display, until: until)
        if result != .alreadyPast { reportKeepAwake(result) }
    }

    /// The sensor hub was swapped: re-subscribe what reads it (mic recovery, an open panel) on
    /// the new one. Keep-awake, dimming and the mic mute stay exactly as they are.
    private func sensorHubChanged() {
        guard isRunning else { return }
        micRecoveryToken?.cancel()
        micRecoveryToken = nil
        recoverMicGain()
        if let panelModel, panelModel.isOpen {
            // Re-subscribe the open panel on the new hub, keeping the user's place in it.
            let focus = panelModel.focus
            panelModel.close()
            panelModel.open()
            panelModel.focus = focus
        }
    }

    /// Puts back a mic qalm left muted (a crash, a quit or a switch while it was unplugged), then
    /// waits for any that is not attached yet.
    private func recoverMicGain() {
        audio.recoverMicGain()
        watchForMicRecovery()
    }

    /// Any audio change can leave a mic waiting to be put back (muting another mic while the first
    /// is unplugged), so the wait starts from here too, not only at start or on a hub swap.
    private func audioChanged() {
        refreshModel()
        watchForMicRecovery()
    }

    /// While a saved record waits for its mic, waits for an input device to appear (an event, no
    /// polling) and drops the subscription once nothing waits. Never calls back into `audio`
    /// itself, so an `onChange` from recovery cannot loop.
    private func watchForMicRecovery() {
        guard isRunning, micRecoveryToken == nil, isEnabled(.audio), audio.hasPendingGainRecovery else { return }
        micRecoveryToken = context.sensors.subscribe(["audio.input.device"], demand: .live) { [weak self] _ in
            guard let self else { return }
            self.audio.recoverMicGain()
            if !self.audio.hasPendingGainRecovery {
                self.micRecoveryToken?.cancel()
                self.micRecoveryToken = nil
            }
        }
    }

    func toggleKeepAwake() {
        guard isEnabled(.keepAwake) else { return }
        if let result = keepAwake.toggle(display: context.settings.get(.controlKeepAwakeDisplay)) {
            reportKeepAwake(result)
        }
    }

    func toggleMic() {
        guard isEnabled(.audio) else { return }
        if case .failed(let message) = audio.toggleMic() { briefNotice("control.audio.failed", "Microphone", message) }
    }

    func chooseOutput() {
        guard isEnabled(.audio) else { return }
        context.commandBar.show(prefill: "output ")
    }

    func toggleDim() {
        guard isEnabled(.dim) else { return }
        if dimming.isDimmed {
            dimming.off()
        } else if let display = dimming.resolve(nil),
                  case .failed(let message) = dimming.set(dimming.lastLevel, on: display) {
            briefNotice("control.dim.failed", "Dimming", message)
        }
    }

    // MARK: Verbs (spec 3.7)

    /// Registers the verbs of every enabled part, after removing all of Control's verbs, so a
    /// part switched off loses its verbs at once.
    private func registerVerbs() {
        let verbs = context.verbs
        verbs.unregisterAll(for: .control)
        guard isRunning else { return }
        if isEnabled(.system) { systemVerbs().forEach(verbs.register) }
        if isEnabled(.keepAwake) { keepAwakeVerbs().forEach(verbs.register) }
        if isEnabled(.audio) { audioVerbs().forEach(verbs.register) }
        if isEnabled(.dim) { dimVerbs().forEach(verbs.register) }
    }

    /// A verb that re-checks its part's switch when it runs.
    private func verb(_ id: String, _ title: String, part: ControlPart, parameters: [VerbParameter] = [],
                      effect: VerbEffect, affects: [MetricID] = [],
                      describe: @escaping @MainActor @Sendable ([String: VerbValue]) async -> String,
                      run: @escaping @MainActor @Sendable (ControlFeature, [String: VerbValue]) async -> VerbOutcome) -> Verb {
        Verb(id: id, title: title, feature: .control, parameters: parameters, effect: effect, affects: affects,
             describe: describe,
             run: { [weak self] params, _ in
                 guard let self, self.isRunning, self.isEnabled(part) else { return .failed("feature is off") }
                 return await run(self, params)
             })
    }

    private func systemVerbs() -> [Verb] {
        SystemAction.allCases.map { action in
            verb(action.verbID, action.title, part: .system, effect: action.effect,
                 describe: { _ in action == .emptyTrash ? "Permanently delete everything in the Trash" : action.subtitle },
                 run: { feature, _ in await feature.system.runAsVerb(action) })
        }
    }

    private func keepAwakeVerbs() -> [Verb] {
        let affects: [MetricID] = ["power.assertions"]
        return [
            verb("control.keepAwake", "Keep awake", part: .keepAwake,
                 parameters: [VerbParameter(name: "duration", title: "Duration", kind: .duration, isRequired: false),
                              VerbParameter(name: "display", title: "Keep the screen on", kind: .flag, isRequired: false),
                              VerbParameter(name: "until", title: "Until (a time such as 17:00 or 5pm)", kind: .text,
                                            isRequired: false)],
                 effect: .benign, affects: affects,
                 describe: { [weak self] params in
                     guard let span = Self.awakeSpan(params) else { return Self.awakeProblem(params) }
                     let display = params["display"]?.flag ?? self?.context.settings.get(.controlKeepAwakeDisplay) ?? true
                     return span.title(display: display)
                 },
                 run: { feature, params in
                     guard let span = Self.awakeSpan(params) else { return .failed(Self.awakeProblem(params)) }
                     let display = params["display"]?.flag ?? feature.context.settings.get(.controlKeepAwakeDisplay)
                     return Self.outcome(feature.keepAwake.start(display: display, until: span.endDate(from: feature.deps.now())),
                                         span: span, display: display)
                 }),
            verb("control.toggleKeepAwake", "Keep awake on or off", part: .keepAwake, effect: .benign, affects: affects,
                 describe: { _ in "Turn keep awake on until you turn it off, or off if it is on" },
                 run: { feature, _ in
                     let display = feature.context.settings.get(.controlKeepAwakeDisplay)
                     guard let result = feature.keepAwake.toggle(display: display) else { return .done("Keep awake off") }
                     return Self.outcome(result, span: .indefinite, display: display)
                 }),
            verb("control.keepAwakeOff", "Turn off keep awake", part: .keepAwake, effect: .benign, affects: affects,
                 describe: { _ in "Let the Mac and its screen sleep as usual again" },
                 run: { feature, _ in
                     feature.keepAwake.release(.user)
                     return .done("Keep awake off")
                 }),
        ]
    }

    /// The span a `control.keepAwake` call asks for: `until` (a time of day) wins over
    /// `duration`; neither holds until turned off. nil when `until` is not a time or the duration
    /// is out of range (`awakeProblem` says which).
    private static func awakeSpan(_ params: [String: VerbValue]) -> AwakeSpan? {
        if let text = params["until"]?.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            return DurationParser.clockTime(text).map { .until(hour: $0.hour, minute: $0.minute) }
        }
        // A duration must be 1 second to 7 days (a fraction of a second counts as 1). Anything
        // else, such as not-a-number, infinity, zero or 1e300 from a rule or tool, is refused:
        // it must never fall through to "until turned off".
        if let seconds = params["duration"]?.seconds {
            guard seconds.isFinite, seconds > 0, seconds <= Self.longestAwake else { return nil }
            return .duration(max(seconds, 1))
        }
        return .indefinite
    }

    /// Why `awakeSpan` refused the call.
    private static func awakeProblem(_ params: [String: VerbValue]) -> String {
        if let text = params["until"]?.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            return notATime(params)
        }
        return "Keep awake can last from 1 second to 7 days"
    }

    /// The longest timed keep-awake: 7 days, as the command bar's parser allows.
    static let longestAwake: TimeInterval = 604_800

    private static func notATime(_ params: [String: VerbValue]) -> String {
        "\"\(params["until"]?.text ?? "")\" is not a time of day (try 17:00 or 5pm)"
    }

    private static func outcome(_ result: KeepAwakeController.StartResult, span: AwakeSpan, display: Bool) -> VerbOutcome {
        switch result {
        case .started: return .done(span.title(display: display))
        case .alreadyPast: return .failed("That time has already passed")
        case .batteryLow(let p): return .failed("The battery is at \(p)%, at or below where keep awake stops")
        case .failed: return .failed("macOS would not keep the Mac awake")
        }
    }

    private func audioVerbs() -> [Verb] {
        [
            verb("control.setVolume", "Set output volume", part: .audio,
                 parameters: [VerbParameter(name: "level", title: "Level (%)", kind: .number(0...100))],
                 effect: .benign, affects: ["audio.output.volume", "audio.output.muted"],
                 describe: { params in "Set the output volume to \(Int(params["level"]?.number ?? 0))%" },
                 run: { feature, params in feature.audio.setVolume(percent: params["level"]?.number ?? 0).verbOutcome }),
            verb("control.setMute", "Mute or unmute output", part: .audio,
                 parameters: [VerbParameter(name: "muted", title: "Muted", kind: .flag)],
                 effect: .benign, affects: ["audio.output.muted"],
                 describe: { params in (params["muted"]?.flag ?? true) ? "Mute the output" : "Unmute the output" },
                 run: { feature, params in feature.audio.setOutputMuted(params["muted"]?.flag ?? true).verbOutcome }),
            verb("control.setMicMute", "Mute or unmute the microphone", part: .audio,
                 parameters: [VerbParameter(name: "muted", title: "Muted", kind: .flag)],
                 effect: .benign, affects: ["audio.input.muted", "audio.input.gain"],
                 describe: { params in (params["muted"]?.flag ?? true) ? "Mute the microphone" : "Unmute the microphone" },
                 run: { feature, params in feature.audio.setMicMuted(params["muted"]?.flag ?? true).verbOutcome }),
            verb("control.setOutputDevice", "Switch audio output", part: .audio,
                 parameters: [VerbParameter(name: "name", title: "Device name", kind: .text)],
                 effect: .benign, affects: ["audio.output.device", "audio.devices"],
                 describe: { params in "Switch the audio output to \(params["name"]?.text ?? "?")" },
                 run: { feature, params in feature.audio.select(named: params["name"]?.text ?? "", .output).verbOutcome }),
            verb("control.setInputDevice", "Switch audio input", part: .audio,
                 parameters: [VerbParameter(name: "name", title: "Device name", kind: .text)],
                 effect: .benign, affects: ["audio.input.device", "audio.devices"],
                 describe: { params in "Switch the audio input to \(params["name"]?.text ?? "?")" },
                 run: { feature, params in feature.audio.select(named: params["name"]?.text ?? "", .input).verbOutcome }),
        ]
    }

    private func dimVerbs() -> [Verb] {
        guard DimmingFeature.isVerified else { return [] }
        return [
            verb("control.setDim", "Software dimming", part: .dim,
                 parameters: [VerbParameter(name: "level", title: "Dim (%), 0 is off", kind: .number(0...100)),
                              VerbParameter(name: "display", title: "Display (main, pointer or a name)", kind: .text,
                                            isRequired: false)],
                 effect: .benign,
                 describe: { params in
                     let level = Int(params["level"]?.number ?? 0)
                     return level == 0 ? "Turn software dimming off" : "Dim the screen by \(level)%"
                 },
                 run: { feature, params in
                     let level = Int((params["level"]?.number ?? 0).rounded())
                     let spec = params["display"]?.text
                     if level == 0 && spec == nil { return feature.dimming.off().verbOutcome }
                     guard let display = feature.dimming.resolve(spec) else {
                         return .failed("No single display matches \"\(spec ?? "")\"")
                     }
                     return feature.dimming.set(level, on: display).verbOutcome
                 }),
        ]
    }

    // MARK: Feedback

    private func keepAwakeChanged() {
        if keepAwake.lastRelease == .battery {
            notice("control.keepAwake.battery", "Keep awake stopped",
                   "The battery reached \(context.settings.get(.controlKeepAwakeBatteryFloor))%, so the Mac may sleep again.")
        }
        refreshModel()
    }

    private func reportKeepAwake(_ result: KeepAwakeController.StartResult) {
        switch result {
        case .started: break
        case .alreadyPast: notice("control.keepAwake.failed", "Keep awake", "That time has already passed.")
        case .batteryLow(let p):
            notice("control.keepAwake.failed", "Keep awake not started",
                   "The battery is at \(p)%, at or below the \(context.settings.get(.controlKeepAwakeBatteryFloor))% floor.")
        case .failed: notice("control.keepAwake.failed", "Keep awake", "macOS would not keep the Mac awake. Try again.")
        }
    }

    /// A refusal from a key or a row: shown for a few seconds, then gone on its own.
    private func briefNotice(_ id: String, _ title: String, _ message: String) {
        notice(id, title, message)
        briefTasks[id]?.cancel()
        let notices = context.notices
        let sleep = deps.statusSleep
        briefTasks[id] = Task { @MainActor in
            try? await sleep(ControlPanelModel.failureDuration)
            guard !Task.isCancelled else { return }
            notices.dismiss(id: id)
        }
    }

    private var briefTasks: [String: Task<Void, Never>] = [:]

    private func notice(_ id: String, _ title: String, _ message: String) {
        context.notices.show(Notice(id: id, title: title, message: message))
    }

    private func refreshModel() {
        model.keepAwakeEnabled = isEnabled(.keepAwake)
        model.keepAwakeOn = keepAwake.isOn
        model.dimmed = dimming.isDimmed
        model.micMutedByQalm = audio.micMutedByQalm != nil
        panelModel?.controllerChanged()
    }
}

/// A menu item that runs a closure.
@MainActor final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() {
        handler()
    }
}
