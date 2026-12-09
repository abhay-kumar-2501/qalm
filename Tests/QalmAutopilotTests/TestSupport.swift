import CoreGraphics
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

// MARK: - Settings

@MainActor final class InMemorySettings: SettingsStoring {
    private var values: [String: any Sendable] = [:]

    func get<V>(_ key: SettingKey<V>) -> V { (values[key.name] as? V) ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

// MARK: - Temporary folders

final class TempDir: Sendable {
    let url: URL

    /// A unique folder name with no digits. The engine passes tool output through the credential
    /// filter before it records what the task read (`CredentialFilter.redact`), and a random UUID
    /// now and then holds a run of digits that reads as a card number or a code. A path in a fake
    /// listing was then rewritten, so the engine never saw it as read content and a test that
    /// depends on that failed one run in many. A fixed alphabet cannot.
    static func uniqueName() -> String {
        String(UUID().uuidString.map { char -> Character in
            guard let digit = char.wholeNumberValue, char.isASCII else { return char }
            return Character(UnicodeScalar(UInt8(ascii: "g") + UInt8(digit)))
        })
    }

    init() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("qalm-autopilot-tests-\(Self.uniqueName())", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.resolvingSymlinksInPath()
    }

    func folder(_ name: String) -> URL {
        let u = url.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    func file(_ path: String, _ contents: String = "x") -> URL {
        let u = url.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(contents.utf8).write(to: u)
        return u
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// A Trash stand-in that moves items into a folder of the temp dir.
func fakeTrash(_ dir: TempDir) -> @Sendable (URL) throws -> Void {
    let trash = dir.folder(".Trash-test")
    return { url in
        try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
}

// MARK: - Model

/// Routes `plan` and `act` requests to one `ScriptedAutopilotModel` (in the order the engine
/// sends them: the plan, then each step conversation's turns) and answers `verify` and
/// `classify` with closures, recording every helper request. With `plans`, `plan` requests play
/// that script instead (for a looping actor whose re-plans must still parse).
final class TestModel: AutopilotModel {
    let script: ScriptedAutopilotModel
    let planner: ScriptedAutopilotModel?
    private let verifyReply: @Sendable (AutopilotModelRequest) throws -> String
    private let classifyReply: @Sendable (AutopilotModelRequest) -> String
    private let helperRequests = Mutex<[AutopilotModelRequest]>([])
    private let actLog = Mutex<[AutopilotModelRequest]>([])
    let changes = Listeners()

    init(_ steps: [ScriptedAutopilotModel.Step],
         whenExhausted: (@Sendable (AutopilotModelRequest) -> AutopilotModelTurn)? = nil,
         plans: [ScriptedAutopilotModel.Step]? = nil,
         verify: @escaping @Sendable (AutopilotModelRequest) throws -> String = { _ in #"{"verdict": "pass", "evidence": "looks right", "missing": []}"# },
         classify: @escaping @Sendable (AutopilotModelRequest) -> String = { request in
             request.system.contains("injection") ? #"{"injection": true, "passage": "", "reason": "aimed at an AI"}"#
                 : #"{"effect": "localReversible", "reason": "harmless"}"#
         }) {
        script = ScriptedAutopilotModel(steps, whenExhausted: whenExhausted)
        planner = plans.map { ScriptedAutopilotModel($0) }
        verifyReply = verify
        classifyReply = classify
    }

    /// Plan and act requests, recorded (and signalled) before the script plays the step, so a
    /// test can wait for the request of a `.hang` step, which never returns.
    var actRequests: [AutopilotModelRequest] { actLog.withLock { $0 } }
    /// Act requests only (step conversations).
    var stepRequests: [AutopilotModelRequest] { actRequests.filter { $0.purpose == .act } }
    var planRequests: [AutopilotModelRequest] { actRequests.filter { $0.purpose == .plan } }
    var verifyRequests: [AutopilotModelRequest] { helpers.filter { $0.purpose == .verify } }
    var helpers: [AutopilotModelRequest] { helperRequests.withLock { $0 } }

    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        switch request.purpose {
        case .act, .plan:
            actLog.withLock { $0.append(request) }
            changes.signal()
            if request.purpose == .plan, let planner { return try await planner.turn(request) }
            return try await script.turn(request)
        case .verify:
            helperRequests.withLock { $0.append(request) }
            return ScriptedAutopilotModel.textTurn(try verifyReply(request), usage: Usage(inputTokens: 50, outputTokens: 10))
        case .classify, .read, .induce, .bind:
            helperRequests.withLock { $0.append(request) }
            return ScriptedAutopilotModel.textTurn(classifyReply(request), usage: Usage(inputTokens: 50, outputTokens: 10))
        }
    }
}

// MARK: - Tools

/// A configurable tier 1 tool that counts its runs and signals each run, finish and cancel.
final class FakeTool: AutopilotTool {
    let name: String
    let description = "A test tool."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier: AutopilotTier
    let effect: ToolEffect
    private let output: @Sendable (JSON) -> AutopilotToolOutput
    private let hangs: Bool
    private let gate: Latch?
    private let preview: (@Sendable (JSON) -> [String])?
    private let declaredClass: ActionClass?
    private let state = Mutex<(runs: Int, finished: Int, inputs: [JSON], cancelled: Bool)>((0, 0, [], false))
    let changes = Listeners()

    /// `hangs`: runs until its task is cancelled (a long operation that honours the stop).
    /// `gate`: holds each run, ignoring cancellation, until the test opens it (an operation in
    /// progress that completes whatever happens); then `output` runs.
    init(_ name: String, effect: ToolEffect = .read, tier: AutopilotTier = .directAPI, hangs: Bool = false, gate: Latch? = nil,
         output: @escaping @Sendable (JSON) -> AutopilotToolOutput = { _ in AutopilotToolOutput(content: "ok") },
         preview: (@Sendable (JSON) -> [String])? = nil, actionClass: ActionClass? = nil) {
        self.declaredClass = actionClass
        self.name = name
        self.effect = effect
        self.tier = tier
        self.hangs = hangs
        self.gate = gate
        self.preview = preview
        self.output = output
    }

    var runs: Int { state.withLock { $0.runs } }
    /// Runs that returned their output.
    var finished: Int { state.withLock { $0.finished } }
    var inputs: [JSON] { state.withLock { $0.inputs } }
    var sawCancellation: Bool { state.withLock { $0.cancelled } }

    func describe(input: JSON) -> String { "\(name) \(input.encodedString)" }
    func actionClass(for input: JSON) -> ActionClass? { declaredClass }
    func previewLines(input: JSON) -> [String] { preview?(input) ?? [describe(input: input)] }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        state.withLock { $0.runs += 1; $0.inputs.append(input) }
        changes.signal()
        if let gate { await gate.wait() }
        if hangs {
            let cancelled = Latch()
            await withTaskCancellationHandler { await cancelled.wait() } onCancel: { cancelled.open() }
            state.withLock { $0.cancelled = true }
            changes.signal()
            return .error("cancelled")
        }
        let result = output(input)
        state.withLock { $0.finished += 1 }
        changes.signal()
        return result
    }
}

// MARK: - Signals

/// A one-way latch: `wait()` returns once `open()` was called (at once if it already was). It
/// ignores cancellation.
final class Latch: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    var isOpen: Bool { state.withLock { $0.open } }

    func open() {
        let waiters = state.withLock { s in
            s.open = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let isOpen = state.withLock { s in
                if !s.open { s.waiters.append(c) }
                return s.open
            }
            if isOpen { c.resume() }
        }
    }
}

/// A change counter that waiters sleep on: `signal()` bumps it and wakes them. A waiter that
/// read the generation before checking its condition cannot miss a change.
final class Changes: Sendable {
    private let state = Mutex<(generation: Int, waiters: [CheckedContinuation<Void, Never>])>((0, []))

    var generation: Int { state.withLock { $0.generation } }

    func signal() {
        let waiters = state.withLock { s in
            s.generation += 1
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once something changed after `generation` (at once if it already did), or when
    /// the waiting task is cancelled.
    func wait(after generation: Int) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let changed = state.withLock { s in
                    let changed = s.generation != generation || Task.isCancelled
                    if !changed { s.waiters.append(c) }
                    return changed
                }
                if changed { c.resume() }
            }
        } onCancel: {
            signal()
        }
    }
}

/// The harnesses a fake reports its changes to.
final class Listeners: Sendable {
    private let list = Mutex<[Changes]>([])
    func add(_ changes: Changes) { list.withLock { $0.append(changes) } }
    func signal() { list.withLock { $0 }.forEach { $0.signal() } }
}

// MARK: - AX and capture

final class FakeAX: AXDriving {
    private let state = Mutex<(nodes: [String: [Int: AXNode]], windows: [String: String], presses: [String], values: [String])>(([:], [:], [], []))

    func add(app: String, window: String = "Window", nodes: [AXNode]) {
        state.withLock { s in
            s.nodes[app] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            s.windows[app] = window
        }
    }

    var presses: [String] { state.withLock { $0.presses } }
    var values: [String] { state.withLock { $0.values } }

    func snapshot(app: String, window: String?) async throws -> AXSnapshot {
        try state.withLock { s in
            guard let nodes = s.nodes[app] else { throw AXDriverError.notRunning(app) }
            return AXSnapshot(appBundleID: app, windowTitle: s.windows[app], nodes: nodes.values.sorted { $0.id < $1.id }, truncated: false)
        }
    }

    func details(app: String, node: Int) async throws -> AXTargetDetails {
        try state.withLock { s in
            guard let n = s.nodes[app]?[node] else { throw AXDriverError.staleNode(node) }
            return AXTargetDetails(info: AXTargetInfo(appBundleID: app, role: n.role, subrole: n.subrole, label: n.label,
                                                      identifier: n.identifier, windowTitle: s.windows[app],
                                                      isDefaultButton: n.isDefaultButton), node: n)
        }
    }

    func press(app: String, node: Int, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            if let expecting, s.nodes[app]?[node].map(AXControlFingerprint.init) != expecting { throw AXDriverError.targetChanged(node) }
            s.presses.append("\(app)#\(node)")
        }
    }
    func setValue(app: String, node: Int, text: String, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            if let expecting, s.nodes[app]?[node].map(AXControlFingerprint.init) != expecting { throw AXDriverError.targetChanged(node) }
            s.values.append("\(app)#\(node)=\(text)")
        }
    }

    func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails {
        let n = AXNode(id: 0, role: "AXMenuItem", label: path.last ?? "")
        return AXTargetDetails(info: AXTargetInfo(appBundleID: app, role: "AXMenuItem", label: path.last ?? "", menuPath: path), node: n)
    }

    func pressMenu(app: String, path: [String]) async throws { state.withLock { $0.presses.append("\(app)>\(path.joined(separator: ">"))") } }

    func element(app: String, at point: CGPoint) async throws -> AXTargetDetails { throw AXDriverError.nothingPressable }
}

/// One element of a fake window. Identity is the object, as `CFEqual` identity is for a live
/// `AXUIElement`; `remove` makes it (and its subtree) gone, so reads of it fail.
final class FakeElement: @unchecked Sendable {
    var attributes: AXNodeAttributes
    var children: [FakeElement]
    private(set) var alive = true

    init(_ role: String, _ label: String = "", identifier: String? = nil, enabled: Bool = true,
         children: [FakeElement] = []) {
        attributes = AXNodeAttributes(role: role, label: label, identifier: identifier, enabled: enabled,
                                      actions: role == "AXButton" ? ["AXPress"] : [])
        self.children = children
    }

    var label: String {
        get { attributes.label }
        set { attributes.label = newValue }
    }

    /// Replaces the child `old` with `new`; `old` and its subtree are gone.
    func replace(_ old: FakeElement, with new: FakeElement) {
        guard let i = children.firstIndex(where: { $0 === old }) else { return }
        children[i] = new
        old.kill()
    }

    private func kill() {
        alive = false
        children.forEach { $0.kill() }
    }
}

struct FakeElementSource: AXTreeSource {
    func read(_ element: FakeElement) -> (attributes: AXNodeAttributes, children: [FakeElement])? {
        element.alive ? (element.attributes, element.children) : nil
    }
    func isSame(_ a: FakeElement, _ b: FakeElement) -> Bool { a === b }
    func hashValue(of element: FakeElement) -> Int { ObjectIdentifier(element).hashValue }
}

/// An AX driver over fake windows whose elements have identity, read and ref'd through the
/// production `AXRefSession` (the same walk, refs and execute-time check as `LiveAXDriver`).
/// Presses record the pressed element's label.
final class FakeTreeAX: AXDriving {
    private struct State {
        var windows: [String: FakeElement] = [:]
        var refs: [String: AXRefSession<FakeElement>] = [:]
        var presses: [String] = []
        var snapshots = 0
        var beforeSnapshot: [Int: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())
    private let source = FakeElementSource()

    func add(app: String, window: FakeElement) { state.withLock { $0.windows[app] = window } }
    /// Runs `change` right before the `n`-th snapshot (counting from 1, every app).
    func beforeSnapshot(_ n: Int, _ change: @escaping @Sendable () -> Void) { state.withLock { $0.beforeSnapshot[n] = change } }
    var presses: [String] { state.withLock { $0.presses } }
    var snapshotCount: Int { state.withLock { $0.snapshots } }

    func snapshot(app: String, window: String?) async throws -> AXSnapshot {
        let hook = state.withLock { s in
            s.snapshots += 1
            return s.beforeSnapshot.removeValue(forKey: s.snapshots)
        }
        hook?()
        return try state.withLock { s in
            guard let root = s.windows[app] else { throw AXDriverError.notRunning(app) }
            var refs = s.refs[app] ?? AXRefSession()
            let (nodes, truncated) = try refs.walk(root: root, source: source, defaultButton: nil)
            s.refs[app] = refs
            return AXSnapshot(appBundleID: app, windowTitle: root.label, nodes: nodes, truncated: truncated)
        }
    }

    private func live(_ s: State, app: String, node: Int, expecting: AXControlFingerprint?) throws -> FakeElement {
        guard s.windows[app] != nil else { throw AXDriverError.notRunning(app) }
        let element = try (s.refs[app] ?? AXRefSession()).resolve(node, expecting: expecting, source: source)
        // Acting on a destroyed element fails, as an AX call on it would.
        guard source.read(element) != nil else { throw AXDriverError.failed("The press failed (AX error -25202).") }
        return element
    }

    func details(app: String, node: Int) async throws -> AXTargetDetails {
        try state.withLock { s in
            let element = try live(s, app: app, node: node, expecting: nil)
            let n = AXNode(id: node, depth: 0, attributes: element.attributes, isDefaultButton: false)
            return AXTargetDetails(info: AXTargetInfo(appBundleID: app, role: n.role, subrole: n.subrole, label: n.label,
                                                      identifier: n.identifier, windowTitle: s.windows[app]?.label),
                                   node: n)
        }
    }

    func press(app: String, node: Int, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            let element = try live(s, app: app, node: node, expecting: expecting)
            s.presses.append(element.label)
        }
    }

    func setValue(app: String, node: Int, text: String, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            let element = try live(s, app: app, node: node, expecting: expecting)
            element.attributes.value = text
        }
    }

    func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails { throw AXDriverError.menuItemNotFound(path) }
    func pressMenu(app: String, path: [String]) async throws { throw AXDriverError.menuItemNotFound(path) }
    func element(app: String, at point: CGPoint) async throws -> AXTargetDetails { throw AXDriverError.nothingPressable }
}

struct FakeCapture: WindowCapturing {
    func capture(app: String, window: String?, highlight: CGRect?) async throws -> WindowImage {
        WindowImage(jpeg: Data([0xFF, 0xD8, 0xFF]), pixelSize: CGSize(width: 100, height: 100),
                    windowFrame: CGRect(x: 0, y: 0, width: 100, height: 100), windowTitle: window ?? "Window")
    }
}

@MainActor final class FakeLifecycle: LifecycleObserving {
    var started = 0
    var stopped = 0
    var fire: (@MainActor () -> Void)?
    func start(onSleepOrLock: @escaping @MainActor () -> Void) { started += 1; fire = onSleepOrLock }
    func stop() { stopped += 1; fire = nil }
    var isInstalled: Bool { fire != nil }
}

/// The harness's clock: virtual time that moves only when the engine sleeps or a test advances
/// it (as the test kit's `FakeClock`). The engine's waits (backoff, courtesy, rate limits) return
/// at once and move the clock on by their length, so budgets in seconds and rate-limit windows
/// count exactly what the engine waited, never how slowly a loaded machine ran the test. A
/// `timer` deadline (the verifier's per-call timeout) fires only once the clock reaches it.
final class TestClock: Sendable {
    private struct State {
        var now: Date
        var timers: [Int: (deadline: Date, waiter: CheckedContinuation<Void, any Error>)] = [:]
        var cancelled: Set<Int> = []
        var nextTimer = 0
    }

    private let state: Mutex<State>
    init(_ start: Date = Date()) { state = Mutex(State(now: start)) }

    var now: Date { state.withLock { $0.now } }
    /// `timer` deadlines registered and not yet fired.
    var pendingTimers: Int { state.withLock { $0.timers.count } }

    /// Moves the clock on and fires every deadline it reached.
    func advance(by seconds: TimeInterval) {
        let due = state.withLock { s in
            s.now = s.now.addingTimeInterval(seconds)
            let due = s.timers.filter { $0.value.deadline <= s.now }
            due.keys.forEach { s.timers[$0] = nil }
            return due.values.map(\.waiter)
        }
        due.forEach { $0.resume() }
    }

    /// The engine's `sleep`: moves the clock on by `duration` and returns at once.
    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        advance(by: Self.seconds(duration))
        await Task.yield()
        try Task.checkCancellation()
    }

    /// The engine's `timer`: returns once the clock reached `now + duration`; throws when the
    /// waiting task is cancelled.
    func timer(for duration: Duration) async throws {
        let id = state.withLock { s in
            defer { s.nextTimer += 1 }
            return s.nextTimer
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let outcome: Result<Void, any Error>? = state.withLock { s in
                    if s.cancelled.remove(id) != nil { return .failure(CancellationError()) }
                    let deadline = s.now.addingTimeInterval(Self.seconds(duration))
                    if deadline <= s.now { return .success(()) }
                    s.timers[id] = (deadline, c)
                    return nil
                }
                if let outcome { c.resume(with: outcome) }
            }
        } onCancel: {
            let waiter = state.withLock { s in
                guard let timer = s.timers.removeValue(forKey: id) else {
                    s.cancelled.insert(id)
                    return CheckedContinuation<Void, any Error>?.none
                }
                return timer.waiter
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

// MARK: - Engine harness

@MainActor final class Harness {
    let dir: TempDir
    let settings = InMemorySettings()
    let notices = RecordingNoticePresenter()
    let registry = AutopilotToolRegistry()
    let ax = FakeAX()
    let lifecycle = FakeLifecycle()
    var frontmost: String? = "com.apple.TextEdit"
    let model: TestModel
    private(set) var engine: AutopilotEngine!
    let roots: URL
    /// Signalled by every engine publish and by the fakes (model requests, tool runs).
    let changes = Changes()
    /// The engine's `now`, `sleep` and `timer`: no engine decision depends on wall time.
    let clock = TestClock()
    private var observation: ObservationToken?

    /// `courtesyTimeout` defaults to never: a test that is not about the timeout must not depend
    /// on how many one-second courtesy waits (virtual, see `TestClock`) run before it looks.
    /// `dir` lets a second harness open the same task folders (a relaunch); `writeProbe` sees
    /// every checkpoint write and write-ahead point.
    init(model: TestModel, tools: [any AutopilotTool] = [], screenRecording: Bool = true,
         courtesyTimeout: TimeInterval = .infinity, dir: TempDir = TempDir(),
         writeProbe: (@Sendable (String) -> Void)? = nil, models: (any AutopilotModel)? = nil,
         grants: GrantStore? = nil, axDriver: (any AXDriving)? = nil, maxTasks: Int = 1, governor: (any GovernorSensing)? = nil) {
        self.dir = dir
        self.model = model
        roots = dir.folder("Root")
        settings.set(.autopilotAllowedRoots, [roots.path])
        // Phase 4a: one task at a time unless a test asks for more, so older tests keep their meaning.
        settings.set(.autopilotParallelMaxTasks, maxTasks)
        model.changes.add(changes)
        for tool in tools {
            registry.register(tool)
            (tool as? FakeTool)?.changes.add(changes)
        }
        let store = AuditStore(root: dir.folder("tasks"), writeProbe: writeProbe)
        engine = AutopilotEngine(environment: AutopilotEnvironment(
            model: models ?? model, tools: registry, settings: settings, notices: notices, ax: axDriver ?? ax, capture: FakeCapture(),
            screenRecordingGranted: { screenRecording },
            frontmostApp: { [weak self] in self?.frontmost },
            auditStore: store,
            undoPerformer: FileUndoPerformer(trash: fakeTrash(dir)),
            resolveApp: { name in name.contains(".") ? name : LiveAppLookup.knownNames[name.lowercased()] },
            appCategory: { _ in nil },
            now: { [clock] in clock.now },
            sleep: { [clock] in try await clock.sleep(for: $0) },
            timer: { [clock] in try await clock.timer(for: $0) },
            courtesyTimeout: courtesyTimeout,
            lifecycle: lifecycle, grants: grants, governor: governor,
            trashRoot: { [trash = dir.url.appendingPathComponent("UserTrash")] _ in trash }))
        observation = engine.observe { [changes] _ in changes.signal() }
    }

    var task: AutopilotTaskSnapshot? { engine.tasks.first }

    func state(_ id: TaskID) -> AutopilotTaskState? { engine.tasks.first { $0.id == id }?.state }
    func snapshot(_ id: TaskID) -> AutopilotTaskSnapshot? { engine.tasks.first { $0.id == id } }

    /// Waits until `condition` holds, re-checking it on every engine publish and every fake's
    /// signal: no polling and no wall-clock deadline, so nothing depends on how soon the shared
    /// main actor gets here. Engine time is the harness's `clock`, so the engine itself cannot
    /// take a different path on a loaded machine either. A wait for something that never happens
    /// ends when the suite's time limit cancels the test, and records which wait it was.
    func until(_ what: String = "condition", _ condition: @MainActor () -> Bool,
               sourceLocation: SourceLocation = #_sourceLocation) async {
        while true {
            let generation = changes.generation
            if condition() { return }
            if Task.isCancelled {
                Issue.record("Cancelled (time limit) while waiting for \(what)", sourceLocation: sourceLocation)
                return
            }
            await changes.wait(after: generation)
        }
    }

    /// Submits, waits for the plan card and approves it.
    func startApproved(_ instruction: String = "do the thing") async -> TaskID {
        let id = engine.submit(instruction: instruction)
        await until("plan card") { self.state(id) == .awaitingStart }
        engine.approvePlan(id)
        return id
    }

    func log(_ id: TaskID) -> [[String: JSON]] { engine.auditRecords(id) }
    func logTypes(_ id: TaskID) -> [String] { log(id).compactMap { $0["type"]?.stringValue } }
}

// MARK: - Scripted turns

enum Turns {
    /// A planner reply (structured output) with one step per entry of `apps`. Defaults: tier 1,
    /// effect localReversible, the tool set the app suggests (files for none, ax for tier 2,
    /// vision for tier 3), and a `judged` post-condition on changing steps.
    static func plan(apps: [String?] = [nil], effects: [ToolEffect]? = nil, tiers: [Int]? = nil, folders: [String] = [],
                     toolsets: [String]? = nil, postconditions: [JSON?]? = nil, produces: [[String]]? = nil,
                     dependsOn: [[Int]]? = nil, firstID: Int = 1, clarifications: [String] = [],
                     classes: [String]? = nil, maxOutward: Int = 0) -> ScriptedAutopilotModel.Step {
        .turn(planTurn(apps: apps, effects: effects, tiers: tiers, folders: folders, toolsets: toolsets, postconditions: postconditions,
                       produces: produces, dependsOn: dependsOn, firstID: firstID, clarifications: clarifications,
                       classes: classes, maxOutward: maxOutward))
    }

    /// `classes` and `maxOutward` are the pinned commitments' (PRD 8.4): the class of each step
    /// and the outward actions the plan commits to.
    static func planTurn(apps: [String?] = [nil], effects: [ToolEffect]? = nil, tiers: [Int]? = nil, folders: [String] = [],
                         toolsets: [String]? = nil, postconditions: [JSON?]? = nil, produces: [[String]]? = nil,
                         dependsOn: [[Int]]? = nil, firstID: Int = 1, clarifications: [String] = [],
                         classes: [String]? = nil, maxOutward: Int = 0) -> AutopilotModelTurn {
        let steps: [JSON] = apps.enumerated().map { i, app in
            let tier = tiers?[i] ?? 1
            let surface = tier == 2 ? "ax" : tier == 3 ? "vision" : "native"
            let effect = effects?[i] ?? .localReversible
            let toolset = toolsets?[i] ?? defaultToolset(app: app, tier: tier)
            let condition: JSON = postconditions.map { $0[i] ?? .null }
                ?? (effect == .read ? .null : ["kind": "judged", "rubric": .string("Step \(firstID + i) did what it says")])
            return ["id": .int(Int64(firstID + i)), "title": .string("Step \(firstID + i)"), "surface": .string(surface),
                    "app": app.map { .string($0) } ?? .null, "toolset": .string(toolset), "effect": .string(effect.rawValue),
                    "actionClass": .string(classes?[i] ?? actionClass(effect)), "dependsOn": .array((dependsOn?[i] ?? []).map { .int(Int64($0)) }),
                    "produces": .array((produces?[i] ?? []).map { .string($0) }), "postcondition": condition]
        }
        let plan: JSON = ["clarifications": .array(clarifications.map { .string($0) }), "assumptions": [],
                          "steps": .array(steps),
                          "commitments": ["actionClasses": [], "recipients": [], "sites": [],
                                          "folders": .array(folders.map { .string($0) }), "maxOutward": .int(Int64(maxOutward)),
                                          "spend": "none"],
                          "budget": ["profile": "quick"]]
        return ScriptedAutopilotModel.textTurn(plan.encodedString)
    }

    static func defaultToolset(app: String?, tier: Int) -> String {
        if tier == 2 { return "ax" }
        if tier == 3 { return "vision" }
        switch app {
        case "com.apple.mail": return "mail"
        case "com.apple.Notes": return "notes-docs"
        case "com.apple.Safari": return "web"
        case "com.apple.iCal", "com.apple.reminders": return "calendar"
        case nil: return "files"
        default: return "system"
        }
    }

    static func actionClass(_ effect: ToolEffect) -> String {
        switch effect {
        case .read: "read.local"
        case .localReversible: "write.local"
        case .destructive: "delete.trash"
        case .outward: "send.other"
        case .settings: "settings.change"
        case .blocked: "pay.other"
        }
    }

    static func call(_ name: String, _ input: JSON = [:]) -> ScriptedAutopilotModel.Step {
        .turn(ScriptedAutopilotModel.toolTurn(name, input))
    }

    /// Ends the current step (`step_done`).
    static func done(_ summary: String = "Step done.", outputs: [String: String] = [:]) -> ScriptedAutopilotModel.Step {
        .turn(doneTurn(summary, outputs: outputs))
    }

    static func doneTurn(_ summary: String = "Step done.", outputs: [String: String] = [:],
                         usage: Usage = Usage(inputTokens: 100, outputTokens: 20)) -> AutopilotModelTurn {
        ScriptedAutopilotModel.toolTurn("step_done", ["summary": .string(summary),
                                                      "outputs": .array(outputs.sorted { $0.key < $1.key }.map { ["key": .string($0.key), "value": .string($0.value)] })],
                                        usage: usage)
    }

    static func finish(_ summary: String = "All done.", outcome: String = "succeeded") -> ScriptedAutopilotModel.Step {
        .turn(ScriptedAutopilotModel.toolTurn("finish", ["summary": .string(summary), "outcome": .string(outcome),
                                                         "result_links": []]))
    }

    /// Several tool calls in one assistant turn.
    static func calls(_ list: [(String, JSON)]) -> ScriptedAutopilotModel.Step {
        var content: [JSON] = []
        var toolCalls: [AutopilotToolCall] = []
        for (index, item) in list.enumerated() {
            let id = "toolu_multi_\(index)_\(UUID().uuidString.prefix(4))"
            content.append(["type": "tool_use", "id": .string(id), "name": .string(item.0), "input": item.1])
            toolCalls.append(AutopilotToolCall(id: id, name: item.0, inputJSON: item.1.encoded()))
        }
        return .turn(AutopilotModelTurn(text: "", toolCalls: toolCalls, stopReason: "tool_use", rawContent: .array(content),
                                        usage: Usage(inputTokens: 100, outputTokens: 20)))
    }
}

/// The `tool_result` blocks of the last user message of a request.
func toolResults(_ request: AutopilotModelRequest) -> [[String: JSON]] {
    guard let last = request.messages.last, last["role"]?.stringValue == "user",
          let blocks = last["content"]?.arrayValue else { return [] }
    return blocks.compactMap(\.objectValue).filter { $0["type"]?.stringValue == "tool_result" }
}

func resultText(_ block: [String: JSON]) -> String {
    if let s = block["content"]?.stringValue { return s }
    return block["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n") ?? ""
}
