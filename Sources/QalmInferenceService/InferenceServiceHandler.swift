import Foundation
import QalmInferenceProtocol

/// The model runtime behind the service. The service binary supplies the llama.cpp engine; tests
/// supply a stub. Called only on the handler's work thread, never concurrently.
public protocol InferenceEngine: AnyObject {
    var isLoaded: Bool { get }
    /// Context length of the loaded model, in tokens.
    var contextLength: Int { get }
    /// Loads a model from an open, validated, read-only descriptor the engine may `dup`. Replaces
    /// any loaded model.
    func load(fileDescriptor: Int32, params: InferenceLoadParams) throws(InferenceError) -> InferenceModelInfo
    /// Tokenizes exactly as `generate` will (special tokens added as the model specifies).
    func tokenize(_ text: String) throws(InferenceError) -> [Int32]
    /// Runs one generation from a fresh, empty context. Checks `cancel` at least once per token.
    func generate(promptTokens: [Int32], request: InferenceGenerateRequest,
                  cancel: InferenceCancelFlag) throws(InferenceError) -> InferenceGenerateResult
    /// Frees the model and context.
    func unload()
}

/// A thread-safe flag the XPC queue sets and the work thread polls.
public final class InferenceCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}
    public var isCancelled: Bool { lock.withLock { value } }
    public func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

/// The exported object of the inference service: decodes and validates every request, enforces the
/// caps (`InferenceLimits.service`), serialises work on one thread with an 8 MB stack (llama's
/// grammar parser recurses; a GCD thread has 512 KB) and keeps the XPC queue free so
/// `cancelGeneration` is always heard. It holds no llama code, so tests drive it with a stub engine
/// over a real in-process XPC connection.
public final class InferenceServiceHandler: NSObject, QalmInferenceXPC, @unchecked Sendable {
    private let engine: InferenceEngine          // touched only on `worker`
    private let limits: InferenceLimits
    private let worker = InferenceWorkThread(name: "dev.qalm.inference.work")
    private let exitProcess: @Sendable () -> Void
    private let unloadExitDelay: DispatchTimeInterval
    private let lock = NSLock()
    private var busy = false                    // a load or generation is queued or running
    private var activity: UInt64 = 0            // bumped by every request; read by the unload backstop
    private let cancelFlag = InferenceCancelFlag()

    /// - Parameters:
    ///   - exitProcess: ends the process. The service passes `_exit(0)`; tests record the call.
    ///   - unloadExitDelay: after `unload`, the process ends this long later unless another request
    ///     arrived meanwhile. Normally it ends sooner: the client closes its connection right after
    ///     `unload` replies, and `InferenceServiceLifetime` ends the process once no connection is left.
    public init(engine: InferenceEngine, limits: InferenceLimits = .service,
                unloadExitDelay: DispatchTimeInterval = .seconds(5),
                exitProcess: @escaping @Sendable () -> Void) {
        self.engine = engine
        self.limits = limits
        self.unloadExitDelay = unloadExitDelay
        self.exitProcess = exitProcess
    }

    // MARK: QalmInferenceXPC

    public func loadModel(_ weights: FileHandle, params: Data, reply: @escaping @Sendable (Data) -> Void) {
        noteActivity()
        let fd = weights.fileDescriptor
        let loadParams: InferenceLoadParams
        do throws(InferenceError) {
            loadParams = try InferenceCodec.decode(InferenceLoadParams.self, from: params, limit: limits.maxRequestBytes)
            try loadParams.validate(limits: limits)
            try InferenceWeightsCheck.validate(fileDescriptor: fd, limits: limits)
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<InferenceModelInfo>.failure(error)))
        }
        guard claim() else { return reply(InferenceCodec.encode(InferenceOutcome<InferenceModelInfo>.failure(.busy))) }
        let handle = HandleBox(weights)
        worker.async { [self] in
            // The handle stays alive in this closure, so the descriptor is open while the engine dups it.
            let data = InferenceCodec.outcome { () throws(InferenceError) -> InferenceModelInfo in
                withExtendedLifetime(handle) {}
                return try engine.load(fileDescriptor: fd, params: loadParams)
            }
            finishWork()
            reply(data)
        }
    }

    public func generate(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        noteActivity()
        let req: InferenceGenerateRequest
        do throws(InferenceError) {
            req = try InferenceCodec.decode(InferenceGenerateRequest.self, from: request, limit: limits.maxRequestBytes)
            try req.validate(limits: limits)
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<InferenceGenerateResult>.failure(error)))
        }
        guard claim() else { return reply(InferenceCodec.encode(InferenceOutcome<InferenceGenerateResult>.failure(.busy))) }
        worker.async { [self] in
            let data = InferenceCodec.outcome { () throws(InferenceError) -> InferenceGenerateResult in
                try runGeneration(req)
            }
            finishWork()
            reply(data)
        }
    }

    /// Replies `.busy` while a load or generation is queued or running, so a token count never
    /// waits behind one (and never runs into the client's watchdog because of it).
    public func tokenCount(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        noteActivity()
        let req: InferenceTokenCountRequest
        do throws(InferenceError) {
            req = try InferenceCodec.decode(InferenceTokenCountRequest.self, from: request, limit: limits.maxRequestBytes)
            try Self.validate(req, limits: limits)
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<Int>.failure(error)))
        }
        guard !isBusy else { return reply(InferenceCodec.encode(InferenceOutcome<Int>.failure(.busy))) }
        worker.async { [self] in
            let data = InferenceCodec.outcome { () throws(InferenceError) -> Int in
                guard engine.isLoaded else { throw .modelNotLoaded }
                return try engine.tokenize(req.text).count
            }
            reply(data)
        }
    }

    public func cancelGeneration(reply: @escaping @Sendable (Data) -> Void) {
        cancelFlag.set(true)
        reply(InferenceCodec.encode(InferenceOutcome.success(InferenceEmpty())))
    }

    public func unload(reply: @escaping @Sendable (Data) -> Void) {
        cancelFlag.set(true)                    // a running generation stops at its next token
        let marker = lock.withLock { activity }
        let exitProcess = self.exitProcess
        let delay = unloadExitDelay
        worker.async { [self] in
            engine.unload()
            reply(InferenceCodec.encode(InferenceOutcome.success(InferenceEmpty())))
            // Backstop: end the process even if the client never closes its connection, unless a
            // new request (from a new connection) arrived since `unload`.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [self] in
                if lock.withLock({ activity == marker }) { exitProcess() }
            }
        }
    }

    // MARK: Work

    private static func validate(_ req: InferenceTokenCountRequest, limits: InferenceLimits) throws(InferenceError) {
        guard req.version == InferenceWire.version else { throw .unsupportedVersion(req.version) }
        guard req.text.utf8.count <= limits.maxPromptBytes else {
            throw .promptTooLong(tokens: nil, limit: limits.maxPromptTokens)
        }
    }

    private func runGeneration(_ req: InferenceGenerateRequest) throws(InferenceError) -> InferenceGenerateResult {
        guard engine.isLoaded else { throw .modelNotLoaded }
        let tokens = try engine.tokenize(req.prompt)
        guard !tokens.isEmpty else { throw .emptyPrompt }
        guard tokens.count <= limits.maxPromptTokens else {
            throw .promptTooLong(tokens: tokens.count, limit: limits.maxPromptTokens)
        }
        // The prompt and the whole output budget must fit in the context window.
        let room = engine.contextLength - req.maxTokens
        guard tokens.count <= room else { throw .promptTooLong(tokens: tokens.count, limit: max(0, room)) }
        return try engine.generate(promptTokens: tokens, request: req, cancel: cancelFlag)
    }

    private var isBusy: Bool { lock.withLock { busy } }

    /// Marks the service busy and clears any stale cancel request. False when already busy.
    private func claim() -> Bool {
        lock.withLock {
            if busy { return false }
            busy = true
            cancelFlag.set(false)
            return true
        }
    }

    private func noteActivity() {
        lock.withLock { activity &+= 1 }
    }

    private func finishWork() {
        lock.withLock { busy = false }
    }
}

/// Carries the XPC-delivered FileHandle to the work thread; only its lifetime matters there.
private final class HandleBox: @unchecked Sendable {
    let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
}

/// A serial work queue on one dedicated thread with a large stack. GCD threads have 512 KB stacks,
/// too small for llama.cpp's recursive GBNF parser on a deep grammar.
public final class InferenceWorkThread: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable () -> Void] = []

    public init(name: String, stackSize: Int = 8 * 1024 * 1024) {
        let thread = Thread { [self] in run() }
        thread.name = name
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    public func async(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    /// Runs jobs for the life of the process (the service owns one handler, so one thread).
    private func run() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            job()
        }
    }
}
