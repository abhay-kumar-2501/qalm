import Darwin
import Foundation

/// The model runtime behind the service. The service binary supplies the llama.cpp engine; tests
/// supply a stub. Called only on the handler's serial work queue, never concurrently.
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

/// A thread-safe flag the XPC queue sets and the work queue polls.
public final class InferenceCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}
    public var isCancelled: Bool { lock.withLock { value } }
    public func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

/// The exported object of the inference service: decodes and validates every request, enforces the
/// caps (`InferenceLimits.service`), serialises work on one queue and keeps the XPC queue free so
/// `cancelGeneration` is always heard. It holds no llama code, so tests drive it with a stub engine
/// over a real in-process XPC connection.
public final class InferenceServiceHandler: NSObject, QalmInferenceXPC, @unchecked Sendable {
    private let engine: InferenceEngine          // touched only on workQueue
    private let limits: InferenceLimits
    private let workQueue = DispatchQueue(label: "dev.qalm.inference.work", qos: .userInitiated)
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
    ///     `unload` replies, and the service exits when its last connection closes.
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
        let fd: Int32
        let loadParams: InferenceLoadParams
        do {
            loadParams = try InferenceCodec.decode(InferenceLoadParams.self, from: params, limit: limits.maxRequestBytes)
            try loadParams.validate(limits: limits)
            fd = weights.fileDescriptor
            try Self.validateWeights(fileDescriptor: fd)
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<InferenceModelInfo>.failure(error)))
        }
        guard claim() else { return reply(InferenceCodec.encode(InferenceOutcome<InferenceModelInfo>.failure(.busy))) }
        workQueue.async { [self] in
            // `weights` stays alive in this closure, so the descriptor is open while the engine dups it.
            let data = InferenceCodec.outcome { () throws(InferenceError) -> InferenceModelInfo in
                withExtendedLifetime(weights) {}
                return try engine.load(fileDescriptor: fd, params: loadParams)
            }
            finishWork()
            reply(data)
        }
    }

    public func generate(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        noteActivity()
        let req: InferenceGenerateRequest
        do {
            req = try InferenceCodec.decode(InferenceGenerateRequest.self, from: request, limit: limits.maxRequestBytes)
            try req.validate(limits: limits)
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<InferenceGenerateResult>.failure(error)))
        }
        guard claim() else { return reply(InferenceCodec.encode(InferenceOutcome<InferenceGenerateResult>.failure(.busy))) }
        workQueue.async { [self] in
            let data = InferenceCodec.outcome { () throws(InferenceError) -> InferenceGenerateResult in
                try runGeneration(req)
            }
            finishWork()
            reply(data)
        }
    }

    public func tokenCount(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        noteActivity()
        let req: InferenceTokenCountRequest
        do {
            req = try InferenceCodec.decode(InferenceTokenCountRequest.self, from: request, limit: limits.maxRequestBytes)
            guard req.version == InferenceWire.version else { throw InferenceError.unsupportedVersion(req.version) }
            guard req.text.utf8.count <= limits.maxPromptBytes else {
                throw InferenceError.promptTooLong(tokens: nil, limit: limits.maxPromptTokens)
            }
        } catch {
            return reply(InferenceCodec.encode(InferenceOutcome<Int>.failure(error)))
        }
        workQueue.async { [self] in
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
        workQueue.async { [self] in
            engine.unload()
            reply(InferenceCodec.encode(InferenceOutcome.success(InferenceEmpty())))
            // Backstop: end the process even if the client never closes its connection, unless a
            // new request (from a new connection) arrived since `unload`.
            let exitProcess = self.exitProcess
            workQueue.asyncAfter(deadline: .now() + unloadExitDelay) { [self] in
                if lock.withLock({ activity == marker }) { exitProcess() }
            }
        }
    }

    // MARK: Work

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

    // MARK: Weights handle

    /// The weights handle must be an open, read-only, regular file that starts with the GGUF magic.
    /// Uses only `fstat`, `fcntl` and `pread` on the descriptor: the service never resolves a path.
    public static func validateWeights(fileDescriptor fd: Int32) throws(InferenceError) {
        guard fd >= 0 else { throw .badModelHandle("no file descriptor") }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw .badModelHandle("the handle is not open") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw .badModelHandle("not a regular file") }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, (flags & O_ACCMODE) == O_RDONLY else { throw .badModelHandle("the handle must be read-only") }
        guard info.st_size >= 32 else { throw .badModelHandle("file too small for a GGUF model") }
        var magic = [UInt8](repeating: 0, count: 4)
        let read = magic.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 4, 0) }
        guard read == 4, magic == Array("GGUF".utf8) else { throw .badModelHandle("not a GGUF file") }
    }
}
