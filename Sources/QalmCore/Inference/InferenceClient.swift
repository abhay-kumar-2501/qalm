import AppKit
import Foundation
import IOKit.pwr_mgt
import QalmInferenceProtocol

/// Sleeps for the idle timer or a per-call watchdog. Injectable so tests drive time by hand.
public protocol InferenceClientClock: Sendable {
    /// Returns after `duration`, or throws `CancellationError` when the task is cancelled.
    func sleep(for duration: Duration) async throws
}

/// Wall-clock time, sleep included: the idle timer (a Mac that slept past it unloads on wake).
public struct ContinuousInferenceClientClock: InferenceClientClock {
    public init() {}
    public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration, clock: .continuous) }
}

/// Time the Mac was awake: the per-call watchdog, so lid-closed time never counts against a call.
public struct SuspendingInferenceClientClock: InferenceClientClock {
    public init() {}
    public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration, clock: .suspending) }
}

/// Prevents idle sleep while a generation runs (ONDEVICE-AGENT-PRD 8.4), and only then.
public protocol InferencePowerAssertions: Sendable {
    /// Takes an assertion; nil when it could not be taken (generation runs anyway).
    func begin(reason: String) -> UInt32?
    func end(_ id: UInt32)
}

public struct IOKitInferencePowerAssertions: InferencePowerAssertions {
    public init() {}

    public func begin(reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let type = kIOPMAssertionTypePreventUserIdleSystemSleep
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    public func end(_ id: UInt32) { IOPMAssertionRelease(id) }
}

/// An observation that stops when `end()` is called or the object is released.
public final class InferenceObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var onEnd: (@Sendable () -> Void)?

    /// `@Sendable` so a closure made in a main-actor method (the sleep sources) is not inferred
    /// main-actor isolated: `end()` runs on the client actor or in `deinit`, and Swift 6 traps
    /// (SIGTRAP) when an isolated closure is called off its actor.
    public init(_ onEnd: @escaping @Sendable () -> Void) { self.onEnd = onEnd }
    deinit { end() }

    public func end() {
        let action = lock.withLock { () -> (() -> Void)? in
            defer { onEnd = nil }
            return onEnd
        }
        action?()
    }
}

/// Tells the client the Mac is about to sleep. Injectable so tests can fire it.
public protocol InferenceSleepSource: Sendable {
    /// Calls `handler` (on any thread) before each system sleep until the observation ends.
    @MainActor func observeWillSleep(_ handler: @escaping @Sendable () -> Void) -> InferenceObservation
}

private final class ObserverToken: @unchecked Sendable {
    let value: any NSObjectProtocol
    init(_ value: any NSObjectProtocol) { self.value = value }
}

/// `NSWorkspace.willSleepNotification`.
public struct WorkspaceSleepSource: InferenceSleepSource {
    public init() {}

    @MainActor public func observeWillSleep(_ handler: @escaping @Sendable () -> Void) -> InferenceObservation {
        let center = NSWorkspace.shared.notificationCenter
        let token = ObserverToken(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
            handler()
        })
        return InferenceObservation { center.removeObserver(token.value) }
    }
}

/// qalm's side of the sandboxed inference service (ONDEVICE-AGENT-PRD 4.9, 8.2, 8.4). Not linked
/// against llama.cpp: it only speaks `QalmInferenceXPC`.
///
/// - Lazy: constructing a client creates no connection, timer, task, observer or process. The
///   connection is made on the first call, and launchd starts the service on its first message.
/// - Idle unload: `idleTimeout` after the last call ends (default 60 s, clamped to 30...300 s,
///   PRD 8.2), the client sends `unload` and closes the connection, so the service process and its
///   memory go away.
/// - Sleep: XPC services survive sleep and wake. A generation running when the Mac goes to sleep is
///   stopped and fails with `.suspendedForSleep` (retry after wake; the model stays loaded). The
///   watchdog counts only awake time.
/// - Crash or kill of the service: calls in flight fail at once with `.interrupted` (or
///   `.serviceUnavailable` on invalidation), never hang. The next call makes one new connection;
///   idempotent calls (`loadModel`, `tokenCount`) retry once on `.interrupted`. The model is gone
///   after a crash, so a call that needs it gets `.modelNotLoaded` and the caller loads it again.
/// - A watchdog per call: past its budget the call fails with `.timedOut`. For `loadModel`,
///   `generate` and `unload` the connection is also closed, which ends the service and any runaway
///   work; a timed-out `tokenCount` fails alone.
/// - After a cancel (or sleep), later calls wait until the service has actually stopped, so they
///   reach it instead of getting `.busy`.
/// - A power assertion is held only while `generate` runs.
///
/// Not wired into Autopilot yet: the provider adapter lands with the provider seam (PR #83).
public actor InferenceClient {
    public struct Configuration: Sendable {
        public static let idleTimeoutRange: ClosedRange<Duration> = Duration.seconds(30)...Duration.seconds(300)

        private var idle: Duration
        /// Clamped to `idleTimeoutRange`.
        public var idleTimeout: Duration {
            get { idle }
            set { idle = Self.clampIdle(newValue) }
        }
        public var loadTimeout: Duration
        public var generateTimeout: Duration
        public var callTimeout: Duration

        public init(idleTimeout: Duration = .seconds(60), loadTimeout: Duration = .seconds(120),
                    generateTimeout: Duration = .seconds(300), callTimeout: Duration = .seconds(30)) {
            self.idle = Self.clampIdle(idleTimeout)
            self.loadTimeout = loadTimeout
            self.generateTimeout = generateTimeout
            self.callTimeout = callTimeout
        }

        private static func clampIdle(_ value: Duration) -> Duration {
            min(max(value, idleTimeoutRange.lowerBound), idleTimeoutRange.upperBound)
        }
    }

    public typealias ConnectionFactory = @Sendable () -> NSXPCConnection

    /// The embedded service, by name. Tests pass a factory for an in-process listener instead.
    public static let serviceConnection: ConnectionFactory = {
        NSXPCConnection(serviceName: QalmInferenceXPCService.serviceName)
    }

    /// Replies are a generated text plus a few numbers; anything larger is malformed.
    private static let maxReplyBytes = 8 * 1024 * 1024

    private enum CallKind: Sendable {
        case load, generation, query, unload
        var dropsOnTimeout: Bool { self != .query }
        var retriesOnInterrupt: Bool { self == .load || self == .query }
    }

    private struct Pending {
        let generation: Int
        let kind: CallKind
        let result: OneShot<Result<Data, InferenceError>>
        /// Set when the service answered (or can no longer answer: connection dropped, watchdog).
        let serviceDone: OneShot<Void>
    }

    private let configuration: Configuration
    private let makeConnection: ConnectionFactory
    private let idleClock: any InferenceClientClock
    private let watchdogClock: any InferenceClientClock
    private let power: any InferencePowerAssertions
    private let sleepSource: any InferenceSleepSource
    private let limits: InferenceLimits

    private var connection: NSXPCConnection?
    /// Bumped whenever a connection is made or dropped, so late handlers of an old one are ignored.
    private var generation = 0
    private var pending: [UInt64: Pending] = [:]
    private var nextCallID: UInt64 = 0
    private var inFlight = 0
    private var idleTask: Task<Void, Never>?
    private var unloadTask: Task<Void, Never>?
    /// Completes when the service has answered every call that was answered locally (cancel, sleep).
    private var draining: Task<Void, Never>?
    private var sleepObservation: InferenceObservation?
    private var registeringSleep = false

    /// Connections made so far (diagnostics and tests).
    public private(set) var connectionsMade = 0
    public var isConnected: Bool { connection != nil }
    public var isObservingSleep: Bool { sleepObservation != nil }

    public init(configuration: Configuration = .init(),
                connectionFactory: @escaping ConnectionFactory = InferenceClient.serviceConnection,
                idleClock: any InferenceClientClock = ContinuousInferenceClientClock(),
                watchdogClock: any InferenceClientClock = SuspendingInferenceClientClock(),
                power: any InferencePowerAssertions = IOKitInferencePowerAssertions(),
                sleepSource: any InferenceSleepSource = WorkspaceSleepSource(),
                limits: InferenceLimits = .service) {
        self.configuration = configuration
        self.makeConnection = connectionFactory
        self.idleClock = idleClock
        self.watchdogClock = watchdogClock
        self.power = power
        self.sleepSource = sleepSource
        self.limits = limits
    }

    // MARK: Calls

    /// Loads a GGUF model. The host opens `weights` read-only (after verifying its hash); the
    /// service receives the descriptor and never sees a path.
    public func loadModel(_ weights: FileHandle, params: InferenceLoadParams = .init()) async throws(InferenceError) -> InferenceModelInfo {
        try params.validate(limits: limits)
        // Refuse a bad handle here too, so it never starts the service.
        try InferenceWeightsCheck.validate(fileDescriptor: weights.fileDescriptor, limits: limits)
        let body = InferenceCodec.encode(params)
        return try await call(InferenceModelInfo.self, kind: .load, timeout: configuration.loadTimeout) { proxy, reply in
            proxy.loadModel(weights, params: body, reply: reply)
        }
    }

    public func generate(_ request: InferenceGenerateRequest) async throws(InferenceError) -> InferenceGenerateResult {
        try request.validate(limits: limits)
        let body = InferenceCodec.encode(request)
        let assertion = power.begin(reason: "qalm is running an on-device model")
        defer { if let assertion { power.end(assertion) } }
        return try await call(InferenceGenerateResult.self, kind: .generation, timeout: configuration.generateTimeout) { proxy, reply in
            proxy.generate(body, reply: reply)
        }
    }

    /// Replies `.busy` while a load or generation runs.
    public func tokenCount(_ text: String) async throws(InferenceError) -> Int {
        guard text.utf8.count <= limits.maxPromptBytes else {
            throw .promptTooLong(tokens: nil, limit: limits.maxPromptTokens)
        }
        let body = InferenceCodec.encode(InferenceTokenCountRequest(text: text))
        return try await call(Int.self, kind: .query, timeout: configuration.callTimeout) { proxy, reply in
            proxy.tokenCount(body, reply: reply)
        }
    }

    /// Asks a running generation to stop; it returns its partial text with stop reason
    /// `.cancelled`. Does nothing, and starts nothing, when there is no connection.
    public func cancel() {
        guard let connection else { return }
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? QalmInferenceXPC
        proxy?.cancelGeneration { @Sendable _ in }
    }

    /// Ends the service process now: `unload`, then close the connection. Does nothing, and
    /// starts nothing, when there is no connection. Calls made meanwhile wait for it to finish.
    public func unload() async {
        if let unloadTask { return await unloadTask.value }
        guard connection != nil else { return }
        let task = Task { await self.performUnload() }
        unloadTask = task
        await task.value
        unloadTask = nil
    }

    // MARK: Connection

    private func performUnload() async {
        idleTask?.cancel()
        idleTask = nil
        guard connection != nil else { return }      // dropped meanwhile: nothing to stop
        let current = generation
        // The service may exit before its reply arrives; every outcome means the same here.
        _ = await send(InferenceEmpty.self, kind: .unload, timeout: configuration.callTimeout) { proxy, reply in
            proxy.unload(reply: reply)
        }
        dropConnection(generation: current, failing: .cancelled)
    }

    private func activeConnection() -> (NSXPCConnection, Int) {
        if let connection { return (connection, generation) }
        let made = makeConnection()
        made.remoteObjectInterface = QalmInferenceXPCService.makeInterface()
        generation += 1
        let current = generation
        // @Sendable: NSXPC calls these on its own queue (OD0 gotcha G2).
        made.interruptionHandler = { @Sendable [weak self] in
            Task { await self?.dropConnection(generation: current, failing: .interrupted) }
        }
        made.invalidationHandler = { @Sendable [weak self] in
            Task { await self?.dropConnection(generation: current, failing: .serviceUnavailable) }
        }
        made.resume()
        connection = made
        connectionsMade += 1
        return (made, current)
    }

    /// Forgets the connection of `generation` (if it is still the current one), fails its calls in
    /// flight with `error` and invalidates it. The next call reconnects.
    private func dropConnection(generation dropped: Int, failing error: InferenceError) {
        guard dropped == generation, let old = connection else { return }
        connection = nil
        generation += 1
        idleTask?.cancel()
        idleTask = nil
        sleepObservation?.end()
        sleepObservation = nil
        for call in pending.values where call.generation == dropped {
            call.serviceDone.resolve(())
            call.result.resolve(.failure(error))
        }
        old.invalidate()
    }

    /// Starts watching for system sleep while the client is in use (ended when the connection drops).
    private func observeSleepIfNeeded() async {
        guard sleepObservation == nil, !registeringSleep else { return }
        registeringSleep = true
        let source = sleepSource
        let observation = await MainActor.run { () -> InferenceObservation in
            source.observeWillSleep { [weak self] in
                Task { await self?.willSleep() }
            }
        }
        registeringSleep = false
        sleepObservation = observation
    }

    /// Stops a running generation before the Mac sleeps (PRD 8.4).
    private func willSleep() {
        var stopped = false
        for call in pending.values where call.kind == .generation && !call.serviceDone.isResolved {
            if call.result.resolve(.failure(.suspendedForSleep)) { stopped = true }
        }
        if stopped { cancel() }
    }

    /// One call: waits for a running unload and for a cancelled call to drain, pauses the idle
    /// timer, and retries an idempotent call once on `.interrupted`.
    private func call<T: Codable & Sendable>(
        _ type: T.Type, kind: CallKind, timeout: Duration,
        _ body: (QalmInferenceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws(InferenceError) -> T {
        if let unloadTask { await unloadTask.value }
        if let draining { await draining.value }
        if Task.isCancelled { throw .cancelled }
        await observeSleepIfNeeded()
        idleTask?.cancel()
        idleTask = nil
        inFlight += 1
        defer {
            inFlight -= 1
            if inFlight == 0 { scheduleIdleExit() }
        }
        let first = await send(type, kind: kind, timeout: timeout, body)
        if case .failure(.interrupted) = first.result, kind.retriesOnInterrupt, !Task.isCancelled {
            // The service died under an idempotent call (for example just as it exited after an
            // idle unload): one retry on a fresh connection.
            dropConnection(generation: first.generation, failing: .interrupted)
            let retried = await send(type, kind: kind, timeout: timeout, body)
            return try Self.unwrap(retried.result)
        }
        return try Self.unwrap(first.result)
    }

    private static func unwrap<T>(_ result: Result<T, InferenceError>) throws(InferenceError) -> T {
        switch result {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    private func send<T: Codable & Sendable>(
        _ type: T.Type, kind: CallKind, timeout: Duration,
        _ body: (QalmInferenceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async -> (result: Result<T, InferenceError>, generation: Int) {
        let (conn, current) = activeConnection()
        let id = nextCallID
        nextCallID += 1
        let result = OneShot<Result<Data, InferenceError>>()
        let serviceDone = OneShot<Void>()
        pending[id] = Pending(generation: current, kind: kind, result: result, serviceDone: serviceDone)

        let clock = watchdogClock
        let seconds = timeout.seconds
        let watchdog = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            result.resolve(.failure(.timedOut(seconds: seconds)))
            // Only if the service has not answered; then stop it, unless this was a plain query.
            if serviceDone.resolve(()), kind.dropsOnTimeout {
                await self?.dropConnection(generation: current, failing: .timedOut(seconds: seconds))
            }
        }

        if let proxy = conn.remoteObjectProxyWithErrorHandler({ @Sendable error in
            serviceDone.resolve(())
            result.resolve(.failure(Self.map(error)))
        }) as? QalmInferenceXPC {
            body(proxy) { @Sendable data in
                serviceDone.resolve(())
                result.resolve(.success(data))
            }
        } else {
            serviceDone.resolve(())
            result.resolve(.failure(.serviceUnavailable))
        }

        let stopsService = kind == .generation
        let outcome = await withTaskCancellationHandler {
            await result.wait()
        } onCancel: { [weak self] in
            if result.resolve(.failure(.cancelled)), stopsService {
                Task { await self?.cancel() }
            }
        }

        if serviceDone.isResolved {
            watchdog.cancel()
            pending[id] = nil
        } else {
            // Answered here (caller cancelled, Mac going to sleep) while the service is still
            // finishing. Later calls wait for its reply, a dropped connection or the watchdog.
            let previous = draining
            draining = Task {
                await previous?.value
                await serviceDone.wait()
                watchdog.cancel()
                self.pending[id] = nil
            }
        }

        switch outcome {
        case .failure(let error):
            return (.failure(error), current)
        case .success(let data):
            do throws(InferenceError) {
                switch try InferenceCodec.decode(InferenceOutcome<T>.self, from: data, limit: Self.maxReplyBytes) {
                case .success(let value): return (.success(value), current)
                case .failure(let error): return (.failure(error), current)
                }
            } catch {
                return (.failure(error), current)
            }
        }
    }

    private func scheduleIdleExit() {
        idleTask?.cancel()
        idleTask = nil
        guard connection != nil else { return }
        let current = generation
        let clock = idleClock
        let timeout = configuration.idleTimeout
        idleTask = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            await self?.idleExpired(generation: current)
        }
    }

    private func idleExpired(generation expired: Int) async {
        guard expired == generation, inFlight == 0, connection != nil else { return }
        idleTask = nil
        await unload()
    }

    private static func map(_ error: any Error) -> InferenceError {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSXPCConnectionInterrupted { return .interrupted }
        return .serviceUnavailable
    }
}

/// A value set once, awaited by any number of waiters; later sets are ignored. Resolving before
/// `wait` is fine.
final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var waiters: [CheckedContinuation<Value, Never>] = []

    var isResolved: Bool { lock.withLock { value != nil } }

    /// True if this call set the value.
    @discardableResult func resolve(_ newValue: Value) -> Bool {
        lock.lock()
        guard value == nil else { lock.unlock(); return false }
        value = newValue
        let waiting = waiters
        waiters = []
        lock.unlock()
        waiting.forEach { $0.resume(returning: newValue) }
        return true
    }

    func wait() async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            lock.lock()
            if let value {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

private extension Duration {
    var seconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
