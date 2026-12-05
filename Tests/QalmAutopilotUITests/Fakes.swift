import AppKit
import Foundation
import QalmCore
@testable import QalmAutopilotUI

// MARK: Engine fake

/// Records every call the UI makes to the engine and lets a test publish snapshots.
@MainActor final class FakeAutopilot: AutopilotControlling {
    enum Call: Equatable {
        case submit(String), approve(TaskID), revise(TaskID, String), pause(TaskID), resume(TaskID), stop(TaskID)
        case answer(AutopilotAnswer, TaskID), undo(TaskID), resumeInterrupted(TaskID), steer(TaskID, String), stopAll
    }

    private(set) var calls: [Call] = []
    var tasks: [AutopilotTaskSnapshot] = [] { didSet { observers.forEach { $0(tasks) } } }
    private var observers: [@MainActor ([AutopilotTaskSnapshot]) -> Void] = []
    private(set) var observerCount = 0
    var nextID = TaskID()
    /// What `stepLog(for:)` answers, per task.
    var stepLogs: [TaskID: [AutopilotStepLogEntry]] = [:]

    func stepLog(for id: TaskID) async -> [AutopilotStepLogEntry] { stepLogs[id] ?? [] }

    /// The origin app of each submission through `submit(instruction:originApp:)`.
    private(set) var origins: [AutopilotTaskOrigin?] = []

    func submit(instruction: String, originApp: AutopilotTaskOrigin?) -> TaskID {
        origins.append(originApp)
        return submit(instruction: instruction)
    }

    func submit(instruction: String) -> TaskID {
        calls.append(.submit(instruction))
        let id = nextID
        tasks.insert(AutopilotTaskSnapshot(id: id, instruction: instruction, state: .planning), at: 0)
        return id
    }

    func approvePlan(_ id: TaskID) { calls.append(.approve(id)) }
    func revisePlan(_ id: TaskID, instruction: String) { calls.append(.revise(id, instruction)) }
    func pause(_ id: TaskID) { calls.append(.pause(id)) }
    func resume(_ id: TaskID) { calls.append(.resume(id)) }
    func stop(_ id: TaskID) { calls.append(.stop(id)) }
    func answer(_ answer: AutopilotAnswer, for id: TaskID) { calls.append(.answer(answer, id)) }
    func undo(_ id: TaskID) { calls.append(.undo(id)) }
    func resumeInterrupted(_ id: TaskID) { calls.append(.resumeInterrupted(id)) }
    func steer(_ id: TaskID, text: String) { calls.append(.steer(id, text)) }
    func stopAll() { calls.append(.stopAll) }

    func observe(_ onChange: @escaping @MainActor ([AutopilotTaskSnapshot]) -> Void) -> ObservationToken {
        observers.append(onChange)
        observerCount += 1
        return ObservationToken { [weak self] in
            Task { @MainActor in self?.observerCount -= 1 }
        }
    }

    func clearCalls() { calls = [] }

    // Phase 2a
    var grants: [AutonomyGrant] = []
    var saveRefusal: String?
    private(set) var saved: [AutonomyGrant] = []
    private(set) var revoked: [String] = []
    private(set) var autonomySet: [(AutonomyLevel, TaskID)] = []

    func saveGrant(_ grant: AutonomyGrant) -> String? {
        if let saveRefusal { return saveRefusal }
        saved.append(grant)
        if let index = grants.firstIndex(where: { $0.id == grant.id }) { grants[index] = grant } else { grants.insert(grant, at: 0) }
        return nil
    }

    func revokeGrant(id: String) { revoked.append(id); grants.removeAll { $0.id == id } }
    func setAutonomy(_ level: AutonomyLevel, for id: TaskID) { autonomySet.append((level, id)) }
}

// MARK: Activity bus fake

@MainActor final class RecordingActivities: ActivityPosting {
    private(set) var posted: [Activity] = []
    private(set) var ended: [String] = []
    private(set) var current: [Activity] = []

    func post(_ activity: Activity) {
        posted.append(activity)
        if let index = current.firstIndex(where: { $0.id == activity.id }) { current[index] = activity } else { current.append(activity) }
    }

    func end(id: String) {
        ended.append(id)
        current.removeAll { $0.id == id }
    }

    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken { ObservationToken {} }
    func activity(_ id: String) -> Activity? { current.first { $0.id == id } }
    func postCount(_ id: String) -> Int { posted.filter { $0.id == id }.count }
}

// MARK: Snapshot builders

enum Snap {
    static func step(_ id: Int, _ title: String, tier: AutopilotTier = .directAPI, effect: ToolEffect = .localReversible,
                     asks: Bool = false, app: String? = nil) -> AutopilotPlanStep {
        AutopilotPlanStep(id: id, title: title, app: app, tier: tier, effect: effect, asksConfirmation: asks)
    }

    static func plan(_ steps: [AutopilotPlanStep], maxEffect: ToolEffect = .localReversible) -> AutopilotPlan {
        AutopilotPlan(steps: steps, scope: AutopilotScope(apps: ["com.apple.finder"], folders: [], maxEffect: maxEffect, allowedRoots: []))
    }

    static let simplePlan = plan([step(1, "Find the screenshots"), step(2, "Move them"), step(3, "Check the result")])

    static func task(_ state: AutopilotTaskState, id: TaskID = TaskID(), instruction: String = "Move the screenshots into folders by month",
                     plan: AutopilotPlan? = nil, step: Int? = nil, pending: AutopilotPendingRequest? = nil,
                     canUndo: Bool = false, summary: String? = nil, links: [String] = [], elapsed: Double = 12, cost: Double = 0.0421) -> AutopilotTaskSnapshot {
        AutopilotTaskSnapshot(id: id, instruction: instruction, state: state, plan: plan, currentStep: step,
                              currentActivity: step.map { "Working on step \($0)" }, tier: plan == nil ? nil : .directAPI,
                              app: plan == nil ? nil : "com.apple.finder", startedAt: Date(), elapsed: elapsed, costUSD: cost,
                              usage: Usage(inputTokens: 1200, outputTokens: 90), toolRounds: step ?? 0, pending: pending,
                              summary: summary, resultLinks: links, canUndo: canUndo)
    }
}

// MARK: AppContext fakes

@MainActor final class FakeHotkeys: HotkeyRegistering {
    private(set) var descriptors: [HotkeyDescriptor] = []
    private var handlers: [HotkeyID: @MainActor () -> Void] = [:]
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        descriptors.append(descriptor)
        handlers[descriptor.id] = handler
    }
    func fire(_ id: HotkeyID) { handlers[id]?() }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { descriptors.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class FakePermissions: PermissionChecking {
    private(set) var requested: [Permission] = []
    func status(_ permission: Permission) -> PermissionStatus { .granted }
    func request(_ permission: Permission) { requested.append(permission) }
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    private(set) var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool { requests.append(request); return false }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    private(set) var posted = 0
    func post(_ keystroke: SyntheticKeystroke) throws { posted += 1 }
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode: Bool { false }
    var isScreenAsleepOrLocked: Bool { false }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("QalmAutopilotUITests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor struct UIHarness {
    let directory = makeTempDirectory()
    let settings: SettingsStore
    let hotkeys = FakeHotkeys()
    let permissions = FakePermissions()
    let confirm = FakeConfirm()
    let activities = RecordingActivities()
    let engine = FakeAutopilot()
    let keystrokes = FakeKeystrokes()
    let context: AppContext

    init() {
        settings = SettingsStore(fileURL: directory.appendingPathComponent("settings.json"), debounce: .seconds(3600))
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(), permissions: permissions,
                             commandBar: FakeCommandBar(), confirm: confirm, keystrokes: keystrokes,
                             pasteboardGuard: PasteboardGuard(), fileSearch: FakeFileSearch(), power: FakePower(), log: Log(),
                             activities: activities, autopilot: engine, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }
}
