import Foundation
import QalmCore
@testable import QalmAutomations

// Fakes and the harness every engine test builds on. Nothing here touches the real Keychain,
// pasteboard, system settings or sensors.

@MainActor final class FakeConfirm: ConfirmationPresenting {
    var answer = true
    private(set) var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {}
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { [] }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakePermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    private(set) var requested: [Permission] = []
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .granted }
    func request(_ permission: Permission) { requested.append(permission) }
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    var isVisible = false
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

/// One-shot timers that run only when the test advances time.
@MainActor final class ManualScheduler: OneShotScheduling {
    private struct Entry { var id: Int; var due: Double; var body: @MainActor () -> Void }
    private var entries: [Entry] = []
    private var nextID = 0
    private(set) var time: Double = 0

    var pendingCount: Int { entries.count }
    var nextDelay: Double? { entries.map(\.due).min().map { $0 - time } }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        entries.append(Entry(id: id, due: time + max(0, seconds), body: body))
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.entries.removeAll { $0.id == id } }
            } else {
                Task { @MainActor in self?.entries.removeAll { $0.id == id } }
            }
        }
    }

    /// Moves time forward, running every timer that falls due, in order.
    func advance(by seconds: Double) {
        let target = time + seconds
        while let next = entries.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
            entries.removeAll { $0.id == next.id }
            time = max(time, next.due)
            next.body()
        }
        time = target
    }
}

/// A verb call as recorded by the harness.
struct RecordedCall: Equatable {
    var verb: String
    var params: [String: VerbValue]
    var initiator: Initiator
}

@MainActor final class CallRecorder {
    var calls: [RecordedCall] = []
    var runs: [String] { calls.map(\.verb) }
}

@MainActor final class ScriptState {
    var digest = "v1"
}

@MainActor final class FakeAutopilot: AutopilotControlling {
    var submitted: [String] = []
    var approved: [TaskID] = []
    var tasks: [AutopilotTaskSnapshot] = []
    func submit(instruction: String) -> TaskID {
        submitted.append(instruction)
        return TaskID()
    }
    func approvePlan(_ id: TaskID) { approved.append(id) }
    func revisePlan(_ id: TaskID, instruction: String) {}
    func pause(_ id: TaskID) {}
    func resume(_ id: TaskID) {}
    func stop(_ id: TaskID) {}
    func answer(_ answer: AutopilotAnswer, for id: TaskID) {}
    func undo(_ id: TaskID) {}
    func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken { ObservationToken {} }
}

/// Everything an engine test needs: the fake hub, a context with the real verb registry and
/// settings store (temp file), a manual clock and scheduler, and a rule store in a temp folder.
@MainActor final class Harness {
    let hub = FakeSensorHub()
    let registry: VerbRegistry
    let notices = RecordingNoticePresenter()
    let activities = ActivityCenter()
    let confirm = FakeConfirm()
    let permissions = FakePermissions()
    let autopilot = FakeAutopilot()
    let settings: SettingsStore
    let scheduler = ManualScheduler()
    let recorder = CallRecorder()
    let script = ScriptState()
    let directory: URL
    let store: RuleStore
    let context: AppContext
    var clock = Date(timeIntervalSince1970: 1_800_000_000)   // a fixed instant
    var idle: TimeInterval = 0
    private(set) var engine: AutomationEngine!

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QalmAutomationsTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = SettingsStore(fileURL: directory.appendingPathComponent("settings.json"))
        // Both start off for a new user; these tests exercise them on.
        settings.set(.featureEnabled(.autopilot), true)
        settings.set(.featureEnabled(.automations), true)
        registry = VerbRegistry(settings: settings)
        store = RuleStore(directory: directory)
        context = AppContext(hotkeys: FakeHotkeys(), settings: settings, secrets: FakeSecrets(),
                             permissions: permissions, commandBar: FakeCommandBar(), confirm: confirm,
                             keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(),
                             fileSearch: FakeFileSearch(), power: FakePower(), log: Log(),
                             sensors: hub, activities: activities, verbs: registry, autopilot: autopilot,
                             notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        for leaf in ["power.source", "battery.percent", "power.adapter.watts", "thermal.state", "display.external.list",
                     "lid.closed", "audio.devices", "audio.output.device", "bluetooth.connectEvents", "audio.input.inUse",
                     "wifi.ssid", "network.vpn", "system.sleepState", "system.sessionLocked", "system.runningApps",
                     "system.frontmostApp", "storage.volumes", "storage.available", "cpu.top", "system.calendar.nextEvent"] {
            hub.catalog.append(FakeSensorHub.descriptor(MetricID(leaf)))
        }
        // The battery reading carries its unit and no decimals, as the live catalogue does.
        hub.catalog.removeAll { $0.id == "battery.percent" }
        hub.catalog.append(MetricDescriptor(id: "battery.percent", category: .power, title: "Battery", shortLabel: "BAT",
                                            unit: .percent, source: .publicAPI("FakeSensorHub"), maxDemand: .event,
                                            range: 0...100, fractionDigits: 0, keepsHistory: true))
        engine = AutomationEngine(context: context, store: store, scheduler: scheduler,
                                  now: { [unowned self] in self.clock }, idleSeconds: { [unowned self] in self.idle },
                                  scripts: ScriptInspector(digest: { _ in "v1" }, firstLines: { _ in "echo hi" }))
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Replaces the engine with one whose script digest follows `script.digest`.
    func useScriptState() {
        let state = script
        engine = AutomationEngine(context: context, store: store, scheduler: scheduler,
                                  now: { [unowned self] in self.clock }, idleSeconds: { [unowned self] in self.idle },
                                  scripts: ScriptInspector(digest: { _ in MainActor.assumeIsolated { state.digest } },
                                                           firstLines: { _ in "echo hi" }))
    }

    /// Replaces the engine with one that reads real script files (`ScriptInspector.live`).
    func useLiveScriptInspector() { useScriptInspector(.live) }

    /// Replaces the engine with one that uses `inspector`.
    func useScriptInspector(_ inspector: ScriptInspector) {
        engine = AutomationEngine(context: context, store: store, scheduler: scheduler,
                                  now: { [unowned self] in self.clock }, idleSeconds: { [unowned self] in self.idle },
                                  scripts: inspector)
    }

    /// Registers a recording verb.
    func addVerb(_ id: String, feature: FeatureID = .control, effect: VerbEffect = .benign,
                 parameters: [VerbParameter] = [], affects: [MetricID] = [],
                 result: VerbOutcome = .done(nil), onRun: (@MainActor () -> Void)? = nil) {
        let recorder = recorder
        registry.register(Verb(
            id: id, title: id, feature: feature, parameters: parameters, effect: effect, affects: affects,
            describe: { params in "Would \(id) \(params.keys.sorted().map { "\($0)=\(String(describing: params[$0]))" }.joined(separator: ","))" },
            run: { params, ctx in
                recorder.calls.append(RecordedCall(verb: id, params: params, initiator: ctx.initiator))
                onRun?()
                return result
            }))
    }

    func publish(_ id: MetricID, _ value: MetricValue) {
        hub.publish(id, value, date: clock)
    }

    /// Lets in-flight run tasks finish.
    func settle() async {
        // A task may be parked on a question to the user, so this waits a bounded number of turns.
        for _ in 0..<100 { await Task.yield() }
    }

    /// Time moves, timers due run, then tasks settle.
    func advance(_ seconds: Double) async {
        clock = clock.addingTimeInterval(seconds)
        scheduler.advance(by: seconds)
        await settle()
    }

    /// An enabled benign rule with the given trigger and a recording action.
    @discardableResult
    func addRule(_ name: String = "Rule", trigger: Trigger, conditions: [Condition] = [],
                 actions: [ActionSpec]? = nil, limits: RuleLimits = RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 1000),
                 enable: Bool = true) -> Rule {
        let rule = engine.add(Rule(name: name, trigger: trigger, conditions: conditions,
                                   actions: actions ?? [ActionSpec(verb: "test.benign")], limits: limits))
        if enable { _ = engine.setEnabled(rule.id, true) }
        return engine.rule(rule.id) ?? rule
    }
}

extension AutomationEngine {
    var hasRunningTasks: Bool { taskCount > 0 }
}
