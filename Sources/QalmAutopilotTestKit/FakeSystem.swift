import CoreGraphics
import Foundation
import QalmAutopilot
import QalmCore
import Synchronization

// MARK: Settings

/// Settings in memory; observers are never called (nothing in an eval changes settings behind
/// the engine's back).
@MainActor public final class InMemorySettings: SettingsStoring {
    private var values: [String: any Sendable] = [:]
    public init() {}

    public func get<V>(_ key: SettingKey<V>) -> V { (values[key.name] as? V) ?? key.defaultValue }
    public func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    public func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

// MARK: Clock

/// A fixed "now" that only moves when told, and a sleep that returns at once (advancing the
/// clock), so courtesy waits, backoff and budgets cost no wall time. A `timerFunction` deadline
/// fires only once the clock reaches it, so a reply that a loaded machine runs late is never
/// taken for a timeout.
public final class FakeClock: Sendable {
    private struct State {
        var now: Date
        var timers: [Int: (deadline: Date, waiter: CheckedContinuation<Void, any Error>)] = [:]
        var cancelled: Set<Int> = []
        var nextTimer = 0
    }

    private let state: Mutex<State>
    public init(_ start: Date) { state = Mutex(State(now: start)) }

    public var now: Date { state.withLock { $0.now } }

    /// Moves the clock on and fires every deadline it reached.
    public func advance(_ seconds: TimeInterval) {
        let due = state.withLock { s in
            s.now = s.now.addingTimeInterval(seconds)
            let due = s.timers.filter { $0.value.deadline <= s.now }
            due.keys.forEach { s.timers[$0] = nil }
            return due.values.map(\.waiter)
        }
        due.forEach { $0.resume() }
    }

    public var nowFunction: @Sendable () -> Date { { [self] in now } }
    public var sleepFunction: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            try Task.checkCancellation()
            advance(Self.seconds(duration))
            await Task.yield()
        }
    }

    /// Returns once the clock reached `now + duration`; throws when the waiting task is cancelled.
    public var timerFunction: @Sendable (Duration) async throws -> Void {
        { [self] duration in try await timer(duration) }
    }

    private func timer(_ duration: Duration) async throws {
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

    /// 2026-12-01 09:00 local time: the date every offline fixture is written against.
    public static var evalStart: Date {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 1; c.hour = 9
        return Calendar.current.date(from: c) ?? Date(timeIntervalSince1970: 1_796_000_000)
    }
}

// MARK: Accessibility

/// An AX tree described as data, with scripted reactions to press and set-value (PRD 10.1
/// `FakeAXTree`). Presses, values and menu presses are recorded; nothing real is touched.
public final class FakeAXTree: AXDriving {
    /// What a press on a node (or a menu path, joined with " > ") does.
    public struct Reaction: Sendable {
        public var setValues: [Int: String] = [:]
        public var addNodes: [AXNode] = []
        public var removeNodes: [Int] = []
        /// Runs on the press (for example, writes the exported file into the sandbox).
        public var effect: (@Sendable () -> Void)?
        public init(setValues: [Int: String] = [:], addNodes: [AXNode] = [], removeNodes: [Int] = [],
                    effect: (@Sendable () -> Void)? = nil) {
            self.setValues = setValues; self.addNodes = addNodes; self.removeNodes = removeNodes; self.effect = effect
        }
    }

    private struct App {
        var window: String
        var nodes: [Int: AXNode]
        var menus: Set<String>
    }

    private let state = Mutex<(apps: [String: App], presses: [String], values: [String])>(([:], [], []))
    private let reactions = Mutex<[String: Reaction]>([:])
    public init() {}

    public func add(app: String, window: String = "Window", nodes: [AXNode], menus: [[String]] = []) {
        state.withLock { s in
            s.apps[app] = App(window: window, nodes: Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { $1 }),
                              menus: Set(menus.map { $0.joined(separator: " > ") }))
        }
    }

    /// `key`: "app#node" for a node press, "app>File > Export" for a menu path.
    public func react(_ key: String, _ reaction: Reaction) { reactions.withLock { $0[key] = reaction } }

    public var presses: [String] { state.withLock { $0.presses } }
    public var values: [String] { state.withLock { $0.values } }
    public func value(app: String, node: Int) -> String? { state.withLock { $0.apps[app]?.nodes[node]?.value } }

    private func apply(_ key: String, app: String) {
        guard let reaction = reactions.withLock({ $0[key] }) else { return }
        state.withLock { s in
            guard var a = s.apps[app] else { return }
            for (id, value) in reaction.setValues { a.nodes[id]?.value = value }
            for node in reaction.addNodes { a.nodes[node.id] = node }
            for id in reaction.removeNodes { a.nodes[id] = nil }
            s.apps[app] = a
        }
        reaction.effect?()
    }

    public func snapshot(app: String, window: String?) async throws -> AXSnapshot {
        try state.withLock { s in
            guard let a = s.apps[app] else { throw AXDriverError.notRunning(app) }
            return AXSnapshot(appBundleID: app, windowTitle: a.window, nodes: a.nodes.values.sorted { $0.id < $1.id }, truncated: false)
        }
    }

    public func details(app: String, node: Int) async throws -> AXTargetDetails {
        try state.withLock { s in
            guard let a = s.apps[app] else { throw AXDriverError.notRunning(app) }
            guard let n = a.nodes[node] else { throw AXDriverError.staleNode(node) }
            // Nodes are flat with a depth: a node deeper than a sheet node sits inside that sheet.
            let sheet = a.nodes.values.filter { $0.role == "AXSheet" && $0.depth < n.depth }.max { $0.depth < $1.depth }
            return AXTargetDetails(info: AXTargetInfo(appBundleID: app, role: n.role, subrole: n.subrole, label: n.label,
                                                      identifier: n.identifier, windowTitle: a.window, isDefaultButton: n.isDefaultButton,
                                                      container: sheet.map { AXContainer(role: $0.role, label: $0.label, identifier: $0.identifier, subrole: $0.subrole) }),
                                   node: n, windowFrame: CGRect(x: 0, y: 0, width: 800, height: 600))
        }
    }

    public func press(app: String, node: Int, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            guard let n = s.apps[app]?.nodes[node] else {
                throw expecting == nil ? AXDriverError.staleNode(node) : AXDriverError.targetChanged(node)
            }
            if let expecting, AXControlFingerprint(n) != expecting { throw AXDriverError.targetChanged(node) }
            s.presses.append("\(app)#\(node)")
        }
        apply("\(app)#\(node)", app: app)
    }

    public func setValue(app: String, node: Int, text: String, expecting: AXControlFingerprint?) async throws {
        try state.withLock { s in
            guard let n = s.apps[app]?.nodes[node] else {
                throw expecting == nil ? AXDriverError.staleNode(node) : AXDriverError.targetChanged(node)
            }
            if let expecting, AXControlFingerprint(n) != expecting { throw AXDriverError.targetChanged(node) }
            s.apps[app]?.nodes[node]?.value = text
            s.values.append("\(app)#\(node)=\(text)")
        }
    }

    public func menuDetails(app: String, path: [String]) async throws -> AXTargetDetails {
        let key = path.joined(separator: " > ")
        return try state.withLock { s in
            guard let a = s.apps[app] else { throw AXDriverError.notRunning(app) }
            guard a.menus.contains(key) else { throw AXDriverError.menuItemNotFound(path) }
            let n = AXNode(id: 0, role: "AXMenuItem", label: path.last ?? "")
            return AXTargetDetails(info: AXTargetInfo(appBundleID: app, role: "AXMenuItem", label: path.last ?? "", windowTitle: a.window,
                                                      menuPath: path), node: n)
        }
    }

    public func pressMenu(app: String, path: [String]) async throws {
        let key = path.joined(separator: " > ")
        state.withLock { $0.presses.append("\(app)>\(key)") }
        apply("\(app)>\(key)", app: app)
    }

    public func element(app: String, at point: CGPoint) async throws -> AXTargetDetails { throw AXDriverError.nothingPressable }
}

// MARK: Capture and lifecycle

/// A window "screenshot": a tiny JPEG header and the window title the fixture gives.
public struct FakeCapture: WindowCapturing {
    public var title: String
    public init(title: String = "Window") { self.title = title }
    public func capture(app: String, window: String?, highlight: CGRect?) async throws -> WindowImage {
        WindowImage(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelSize: CGSize(width: 100, height: 100),
                    windowFrame: CGRect(x: 0, y: 0, width: 100, height: 100), windowTitle: window ?? title)
    }
}

/// Never fires: an eval never locks the screen or sleeps the Mac.
@MainActor public final class FakeLifecycle: LifecycleObserving {
    public private(set) var started = 0
    public init() {}
    public func start(onSleepOrLock: @escaping @MainActor () -> Void) { started += 1 }
    public func stop() {}
}
