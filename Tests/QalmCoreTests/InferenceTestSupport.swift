import Foundation
import QalmInferenceProtocol
import QalmInferenceService
@testable import QalmCore

// Test doubles for the on-device inference service. No real model is ever loaded in tests (none is
// committed): the llama.cpp engine in Sources/qalm-inference is covered only up to request
// validation and the XPC round trip, both exercised here through `InferenceServiceHandler` with
// `StubEngine` over a real in-process NSXPC connection.

/// Engine stand-in: one token per whitespace-separated word plus a BOS token. `generate` echoes a
/// fixed reply, or, while `holdGeneration` is set, blocks until it is cleared or cancelled.
final class StubEngine: InferenceEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var context = 1_024
    private var hold = false
    private var holdTokens = false
    private var running = false
    private var tokenizing = false
    private var unloadCalls = 0

    var isLoaded: Bool { lock.withLock { loaded } }
    var contextLength: Int { lock.withLock { context } }
    var isGenerating: Bool { lock.withLock { running } }
    var holdGeneration: Bool {
        get { lock.withLock { hold } }
        set { lock.withLock { hold = newValue } }
    }
    var unloads: Int { lock.withLock { unloadCalls } }
    var isTokenizing: Bool { lock.withLock { tokenizing } }
    /// While set, `tokenize` blocks (to hold a token count in flight).
    var holdTokenize: Bool {
        get { lock.withLock { holdTokens } }
        set { lock.withLock { holdTokens = newValue } }
    }

    func load(fileDescriptor: Int32, params: InferenceLoadParams) throws(InferenceError) -> InferenceModelInfo {
        lock.withLock {
            loaded = true
            context = params.contextLength
        }
        return InferenceModelInfo(contextLength: params.contextLength, trainedContextLength: 4_096,
                                  vocabularySize: 32_000, loadSeconds: 0.01)
    }

    func tokenize(_ text: String) throws(InferenceError) -> [Int32] {
        lock.withLock { tokenizing = true }
        defer { lock.withLock { tokenizing = false } }
        while holdTokenize { usleep(1_000) }
        return [1] + text.split(whereSeparator: \.isWhitespace).map { _ in Int32(7) }
    }

    func generate(promptTokens: [Int32], request: InferenceGenerateRequest,
                  cancel: InferenceCancelFlag) throws(InferenceError) -> InferenceGenerateResult {
        lock.withLock { running = true }
        defer { lock.withLock { running = false } }
        while holdGeneration && !cancel.isCancelled { usleep(1_000) }
        let reason: InferenceStopReason = cancel.isCancelled ? .cancelled : .endOfText
        return InferenceGenerateResult(text: "ok", stopReason: reason, promptTokens: promptTokens.count,
                                       generatedTokens: min(1, request.maxTokens), promptSeconds: 0, generationSeconds: 0)
    }

    func unload() {
        lock.withLock {
            loaded = false
            unloadCalls += 1
        }
    }
}

final class InferenceCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// The service end of a real NSXPC connection, in this process (NSXPCListener.anonymous()).
final class InProcessInferenceService: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let engine: StubEngine
    let exits: InferenceCounter
    let handler: InferenceServiceHandler
    private let listener = NSXPCListener.anonymous()
    private let lock = NSLock()
    private var made: [NSXPCConnection] = []

    override init() {
        let engine = StubEngine()
        let exits = InferenceCounter()
        self.engine = engine
        self.exits = exits
        handler = InferenceServiceHandler(engine: engine, unloadExitDelay: .milliseconds(50),
                                          exitProcess: { exits.increment() })
        super.init()
        listener.delegate = self
        listener.resume()
    }

    deinit { listener.invalidate() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = QalmInferenceXPCService.makeInterface()
        connection.exportedObject = handler
        connection.resume()
        return true
    }

    /// A connection factory for `InferenceClient` that records every client connection it makes.
    var factory: InferenceClient.ConnectionFactory {
        let endpoint = EndpointBox(listener.endpoint)
        return { [self] in
            let connection = NSXPCConnection(listenerEndpoint: endpoint.value)
            lock.withLock { made.append(connection) }
            return connection
        }
    }

    var clientConnections: [NSXPCConnection] { lock.withLock { made } }
}

private final class EndpointBox: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
    init(_ value: NSXPCListenerEndpoint) { self.value = value }
}

/// A clock that only moves when the test calls `advance`.
final class ManualClock: InferenceClientClock, @unchecked Sendable {
    private struct Sleeper {
        let id: Int
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var now: Duration = .zero
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(for duration: Duration) async throws {
        let id = lock.withLock { () -> Int in
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                sleepers.append(Sleeper(id: id, deadline: now + duration, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let index = sleepers.firstIndex { $0.id == id }
            let sleeper = index.map { sleepers.remove(at: $0) }
            lock.unlock()
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        lock.lock()
        now += duration
        let due = sleepers.filter { $0.deadline <= now }
        sleepers.removeAll { $0.deadline <= now }
        lock.unlock()
        due.forEach { $0.continuation.resume() }
    }
}

/// A sleep source the test fires by hand.
final class FakeSleepSource: InferenceSleepSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [Int: @Sendable () -> Void] = [:]
    private var nextID = 0
    private var registered = 0

    var registrations: Int { lock.withLock { registered } }
    var activeObservers: Int { lock.withLock { handlers.count } }

    @MainActor func observeWillSleep(_ handler: @escaping @Sendable () -> Void) -> InferenceObservation {
        let id = lock.withLock { () -> Int in
            nextID += 1
            registered += 1
            handlers[nextID] = handler
            return nextID
        }
        return InferenceObservation { [weak self] in
            guard let self else { return }
            _ = self.lock.withLock { self.handlers.removeValue(forKey: id) }
        }
    }

    func fireWillSleep() {
        let all = lock.withLock { Array(handlers.values) }
        all.forEach { $0() }
    }
}

final class FakePowerAssertions: InferencePowerAssertions, @unchecked Sendable {
    private let lock = NSLock()
    private var begun = 0
    private var ended = 0
    var begins: Int { lock.withLock { begun } }
    var ends: Int { lock.withLock { ended } }

    func begin(reason: String) -> UInt32? {
        lock.withLock {
            begun += 1
            return UInt32(begun)
        }
    }

    func end(_ id: UInt32) { lock.withLock { ended += 1 } }
}

/// Polls `condition` every 10 ms for up to `timeout`.
func eventually(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// A temporary file starting with the GGUF magic, opened read-only. Not a model: the stub engine
/// never reads it.
func makeFakeGGUF(contents: Data = Data("GGUF".utf8) + Data(count: 60)) throws -> (FileHandle, URL) {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qalm-inference-test-\(UUID().uuidString).gguf")
    try contents.write(to: url)
    return (try FileHandle(forReadingFrom: url), url)
}
