import Foundation
import IOKit.pwr_mgt
import QalmInferenceProtocol

/// Sleeps for the idle timer and the per-call watchdog. Injectable so tests drive time by hand.
public protocol InferenceClientClock: Sendable {
    /// Returns after `duration`, or throws `CancellationError` when the task is cancelled.
    func sleep(for duration: Duration) async throws
}

public struct SystemInferenceClientClock: InferenceClientClock {
    public init() {}
    public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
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

/// qalm's side of the sandboxed inference service (ONDEVICE-AGENT-PRD 4.9, 8.2, 8.4). Not linked
/// against llama.cpp: it only speaks `QalmInferenceXPC`.
///
/// - Lazy: constructing a client creates no connection, timer, task or process. The connection
///   is made on the first call, and launchd starts the service on its first message.
/// - Idle exit: `idleTimeout` after the last call ends (default 3 minutes), the client sends
///   `unload` and closes the connection, so the service process and its memory go away.
/// - Interruption and invalidation (service crash, kill, Mac sleep and wake): calls in flight fail
///   at once with `.interrupted` or `.serviceUnavailable`, never hang; the next call makes one new
///   connection. The service's model is gone after an interruption, so the caller loads it again
///   (a call that needs it gets `.modelNotLoaded`).
/// - A wall-clock watchdog per call: past its budget the call fails with `.timedOut` and the
///   connection is closed, which ends the service and any runaway generation.
/// - A power assertion is held only while `generate` runs.
///
/// Not wired into Autopilot yet: the provider adapter lands with the provider seam (PR #83).
public actor InferenceClient {
    public struct Configuration: Sendable {
        public var idleTimeout: Duration
        public var loadTimeout: Duration
        public var generateTimeout: Duration
        public var callTimeout: Duration

        public init(idleTimeout: Duration = .seconds(180), loadTimeout: Duration = .seconds(120),
                    generateTimeout: Duration = .seconds(300), callTimeout: Duration = .seconds(30)) {
            self.idleTimeout = idleTimeout
            self.loadTimeout = loadTimeout
            self.generateTimeout = generateTimeout
            self.callTimeout = callTimeout
        }
    }

    public typealias ConnectionFactory = @Sendable () -> NSXPCConnection

    /// The embedded service, by name. Tests pass a factory for an in-process listener instead.
    public static let serviceConnection: ConnectionFactory = {
        NSXPCConnection(serviceName: QalmInferenceService.serviceName)
    }

    /// Replies are a generated text plus a few numbers; anything larger is malformed.
    private static let maxReplyBytes = 8 * 1024 * 1024

    private let configuration: Configuration
    private let makeConnection: ConnectionFactory
    private let clock: any InferenceClientClock
    private let power: any InferencePowerAssertions
    private let limits: InferenceLimits

    private var connection: NSXPCConnection?
    /// Bumped whenever a connection is made or dropped, so late handlers of an old one are ignored.
    private var generation = 0
    private var pending: [UInt64: Pending] = [:]
    private var nextCallID: UInt64 = 0
    private var inFlight = 0
    private var idleTask: Task<Void, Never>?
    private var unloadTask: Task<Void, Never>?

    /// Connections made so far (diagnostics and tests).
    public private(set) var connectionsMade = 0
    public var isConnected: Bool { connection != nil }

    private struct Pending {
        let generation: Int
        let result: OneShot<Result<Data, InferenceError>>
    }

    public init(configuration: Configuration = .init(),
                connectionFactory: @escaping ConnectionFactory = InferenceClient.serviceConnection,
                clock: any InferenceClientClock = SystemInferenceClientClock(),
                power: any InferencePowerAssertions = IOKitInferencePowerAssertions(),
                limits: InferenceLimits = .service) {
        self.configuration = configuration
        self.makeConnection = connectionFactory
        self.clock = clock
        self.power = power
        self.limits = limits
    }

    // MARK: Calls

    /// Loads a GGUF model. The host opens `weights` read-only (after verifying its hash); the
    /// service receives the descriptor and never sees a path.
    public func loadModel(_ weights: FileHandle, params: InferenceLoadParams = .init()) async throws(InferenceError) -> InferenceModelInfo {
        try params.validate(limits: limits)
        // Refuse a bad handle here too, so it never starts the service.
        try InferenceServiceHandler.validateWeights(fileDescriptor: weights.fileDescriptor)
        let body = InferenceCodec.encode(params)
        return try await call(InferenceModelInfo.self, timeout: configuration.loadTimeout) { proxy, reply in
            proxy.loadModel(weights, params: body, reply: reply)
        }
    }

    public func generate(_ request: InferenceGenerateRequest) async throws(InferenceError) -> InferenceGenerateResult {
        try request.validate(limits: limits)
        let body = InferenceCodec.encode(request)
        let assertion = power.begin(reason: "qalm is running an on-device model")
        defer { if let assertion { power.end(assertion) } }
        return try await call(InferenceGenerateResult.self, timeout: configuration.generateTimeout,
                              cancelsGeneration: true) { proxy, reply in
            proxy.generate(body, reply: reply)
        }
    }

    public func tokenCount(_ text: String) async throws(InferenceError) -> Int {
        guard text.utf8.count <= limits.maxPromptBytes else {
            throw .promptTooLong(tokens: nil, limit: limits.maxPromptTokens)
        }
        let body = InferenceCodec.encode(InferenceTokenCountRequest(text: text))
        return try await call(Int.self, timeout: configuration.callTimeout) { proxy, reply in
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
        _ = try? await send(InferenceEmpty.self, timeout: configuration.callTimeout) { proxy, reply in
            proxy.unload(reply: reply)
        }
        dropConnection(generation: current, failing: .cancelled)
    }

    private func activeConnection() -> (NSXPCConnection, Int) {
        if let connection { return (connection, generation) }
        let made = makeConnection()
        made.remoteObjectInterface = QalmInferenceService.makeInterface()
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
        for call in pending.values where call.generation == dropped {
            call.result.resolve(.failure(error))
        }
        old.invalidate()
    }

    /// One call with the idle timer paused, waiting for a running `unload` first.
    private func call<T: Codable & Sendable>(
        _ type: T.Type, timeout: Duration, cancelsGeneration: Bool = false,
        _ body: (QalmInferenceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws(InferenceError) -> T {
        if let unloadTask { await unloadTask.value }
        if Task.isCancelled { throw .cancelled }
        idleTask?.cancel()
        idleTask = nil
        inFlight += 1
        defer {
            inFlight -= 1
            if inFlight == 0 { scheduleIdleExit() }
        }
        return try await send(type, timeout: timeout, cancelsGeneration: cancelsGeneration, body)
    }

    private func send<T: Codable & Sendable>(
        _ type: T.Type, timeout: Duration, cancelsGeneration: Bool = false,
        _ body: (QalmInferenceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws(InferenceError) -> T {
        let (conn, current) = activeConnection()
        let id = nextCallID
        nextCallID += 1
        let result = OneShot<Result<Data, InferenceError>>()
        pending[id] = Pending(generation: current, result: result)
        defer { pending[id] = nil }

        let clock = self.clock
        let watchdog = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            if result.resolve(.failure(.timedOut(seconds: timeout.seconds))) {
                await self?.dropConnection(generation: current, failing: .timedOut(seconds: timeout.seconds))
            }
        }
        defer { watchdog.cancel() }

        if let proxy = conn.remoteObjectProxyWithErrorHandler({ @Sendable error in
            result.resolve(.failure(Self.map(error)))
        }) as? QalmInferenceXPC {
            body(proxy) { @Sendable data in result.resolve(.success(data)) }
        } else {
            result.resolve(.failure(.serviceUnavailable))
        }

        let outcome = await withTaskCancellationHandler {
            await result.wait()
        } onCancel: { [weak self] in
            if result.resolve(.failure(.cancelled)), cancelsGeneration {
                Task { await self?.cancel() }
            }
        }
        let data = try outcome.get()
        switch try InferenceCodec.decode(InferenceOutcome<T>.self, from: data, limit: Self.maxReplyBytes) {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    private func scheduleIdleExit() {
        idleTask?.cancel()
        idleTask = nil
        guard connection != nil else { return }
        let current = generation
        let clock = self.clock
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

/// A value set once, awaited once; later sets are ignored. Resolving before `wait` is fine.
final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var continuation: CheckedContinuation<Value, Never>?

    /// True if this call set the value.
    @discardableResult func resolve(_ newValue: Value) -> Bool {
        lock.lock()
        guard value == nil else { lock.unlock(); return false }
        value = newValue
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: newValue)
        return true
    }

    func wait() async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            lock.lock()
            if let value {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                self.continuation = continuation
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
