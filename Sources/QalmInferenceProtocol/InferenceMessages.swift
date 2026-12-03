import Darwin
import Foundation

// Messages exchanged between qalm and the sandboxed inference service (ONDEVICE-AGENT-PRD 4.9).
// Every message is a Codable value carried over XPC as JSON `Data` (Data is NSSecureCoding), so
// the wire format is versioned by `InferenceWire.version` and both sides decode with a size cap.
// Nothing here names a model family: the service is model-agnostic.

/// Wire format version. Bump it when a message changes incompatibly; the service rejects others.
public enum InferenceWire {
    public static let version = 1
}

/// Hard caps the service enforces on every request. The host may ask for less, never more: the
/// service checks each request against these constants, not against anything the host sends.
public struct InferenceLimits: Sendable, Equatable {
    /// Largest prompt, in tokens, after tokenization.
    public var maxPromptTokens: Int
    /// Largest `maxTokens` a generate request may ask for.
    public var maxOutputTokens: Int
    /// Largest prompt in UTF-8 bytes, checked before tokenization so a huge string is refused cheaply.
    public var maxPromptBytes: Int
    /// Largest GBNF grammar in UTF-8 bytes.
    public var maxGrammarBytes: Int
    /// Most stop sequences per request, and the longest one in UTF-8 bytes.
    public var maxStopSequences: Int
    public var maxStopBytes: Int
    /// Largest encoded request accepted over XPC.
    public var maxRequestBytes: Int
    /// Allowed context lengths for `loadModel`.
    public var contextLengthRange: ClosedRange<Int>
    /// Deepest nesting of groups in a GBNF grammar; llama's grammar parser recurses per level.
    public var maxGrammarDepth: Int
    /// Largest model file accepted by `loadModel`, in bytes.
    public var maxModelBytes: Int64

    public init(maxPromptTokens: Int, maxOutputTokens: Int, maxPromptBytes: Int, maxGrammarBytes: Int,
                maxStopSequences: Int, maxStopBytes: Int, maxRequestBytes: Int, contextLengthRange: ClosedRange<Int>,
                maxGrammarDepth: Int = 64, maxModelBytes: Int64 = 8 * 1024 * 1024 * 1024) {
        self.maxGrammarDepth = maxGrammarDepth
        self.maxModelBytes = maxModelBytes
        self.maxPromptTokens = maxPromptTokens
        self.maxOutputTokens = maxOutputTokens
        self.maxPromptBytes = maxPromptBytes
        self.maxGrammarBytes = maxGrammarBytes
        self.maxStopSequences = maxStopSequences
        self.maxStopBytes = maxStopBytes
        self.maxRequestBytes = maxRequestBytes
        self.contextLengthRange = contextLengthRange
    }

    /// The service's caps.
    public static let service = InferenceLimits(
        maxPromptTokens: 8_192, maxOutputTokens: 2_048, maxPromptBytes: 256 * 1024, maxGrammarBytes: 64 * 1024,
        maxStopSequences: 8, maxStopBytes: 64, maxRequestBytes: 512 * 1024, contextLengthRange: 512...16_384)
}

/// Parameters for `loadModel`. The weights themselves arrive as a file handle the host opened.
public struct InferenceLoadParams: Codable, Sendable, Equatable {
    public var version: Int
    /// Context window in tokens (prompt plus output).
    public var contextLength: Int
    /// Layers to offload to the GPU; nil offloads all of them (Metal).
    public var gpuLayers: Int?

    public init(contextLength: Int = 4_096, gpuLayers: Int? = nil) {
        self.version = InferenceWire.version
        self.contextLength = contextLength
        self.gpuLayers = gpuLayers
    }

    public func validate(limits: InferenceLimits = .service) throws(InferenceError) {
        guard version == InferenceWire.version else { throw .unsupportedVersion(version) }
        guard limits.contextLengthRange.contains(contextLength) else {
            throw .invalidParameter("contextLength must be \(limits.contextLengthRange.lowerBound)...\(limits.contextLengthRange.upperBound)")
        }
        if let gpuLayers, gpuLayers < 0 || gpuLayers > 1_000 {
            throw .invalidParameter("gpuLayers must be 0...1000, or nil for all layers")
        }
    }
}

/// What the service reports after a successful load.
public struct InferenceModelInfo: Codable, Sendable, Equatable {
    public var contextLength: Int
    public var trainedContextLength: Int
    public var vocabularySize: Int
    public var loadSeconds: Double

    public init(contextLength: Int, trainedContextLength: Int, vocabularySize: Int, loadSeconds: Double) {
        self.contextLength = contextLength
        self.trainedContextLength = trainedContextLength
        self.vocabularySize = vocabularySize
        self.loadSeconds = loadSeconds
    }
}

/// One generation. The prompt is final text: qalm applies its own reviewed chat template on the host
/// and never runs a template from the model file (PRD 7.3).
public struct InferenceGenerateRequest: Codable, Sendable, Equatable {
    public var version: Int
    public var prompt: String
    public var maxTokens: Int
    /// GBNF grammar that constrains sampling (root rule `root`). JSON Schema is converted to GBNF on
    /// the host; the converter is a later PR.
    public var grammar: String?
    /// 0 is greedy. Must be finite and in 0...2.
    public var temperature: Double
    /// Generation stops before any of these byte sequences; the stop text is not returned.
    public var stop: [String]
    /// Sampling seed for temperature > 0; nil picks a random one.
    public var seed: UInt32?

    public init(prompt: String, maxTokens: Int, grammar: String? = nil, temperature: Double = 0,
                stop: [String] = [], seed: UInt32? = nil) {
        self.version = InferenceWire.version
        self.prompt = prompt
        self.maxTokens = maxTokens
        self.grammar = grammar
        self.temperature = temperature
        self.stop = stop
        self.seed = seed
    }

    /// Checks everything that does not need the tokenizer. Token caps are checked by the service
    /// after tokenizing (`InferenceServiceHandler`).
    public func validate(limits: InferenceLimits = .service) throws(InferenceError) {
        guard version == InferenceWire.version else { throw .unsupportedVersion(version) }
        guard !prompt.isEmpty else { throw .emptyPrompt }
        guard prompt.utf8.count <= limits.maxPromptBytes else {
            throw .promptTooLong(tokens: nil, limit: limits.maxPromptTokens)
        }
        guard maxTokens >= 1, maxTokens <= limits.maxOutputTokens else {
            throw .maxTokensOutOfRange(requested: maxTokens, limit: limits.maxOutputTokens)
        }
        guard temperature.isFinite, temperature >= 0, temperature <= 2 else {
            throw .invalidParameter("temperature must be a number in 0...2")
        }
        guard stop.count <= limits.maxStopSequences else {
            throw .invalidParameter("at most \(limits.maxStopSequences) stop sequences")
        }
        for s in stop where s.isEmpty || s.utf8.count > limits.maxStopBytes {
            throw .invalidParameter("each stop sequence must be 1...\(limits.maxStopBytes) bytes")
        }
        if let grammar {
            guard !grammar.isEmpty, grammar.utf8.count <= limits.maxGrammarBytes else {
                throw .invalidParameter("grammar must be 1...\(limits.maxGrammarBytes) bytes")
            }
            guard InferenceGrammarCheck.nestingDepth(of: grammar) <= limits.maxGrammarDepth else {
                throw .invalidParameter("grammar nests groups deeper than \(limits.maxGrammarDepth) levels")
            }
        }
    }
}

public enum InferenceStopReason: String, Codable, Sendable, Equatable {
    /// The model produced an end-of-generation token.
    case endOfText
    /// `maxTokens` reached.
    case maxTokens
    /// A stop sequence matched.
    case stopSequence
    /// The context window filled up.
    case contextFull
    /// `cancelGeneration` was called.
    case cancelled
}

public struct InferenceGenerateResult: Codable, Sendable, Equatable {
    public var text: String
    public var stopReason: InferenceStopReason
    public var promptTokens: Int
    public var generatedTokens: Int
    /// Wall-clock seconds spent on the prompt (prefill) and on generating tokens.
    public var promptSeconds: Double
    public var generationSeconds: Double

    public init(text: String, stopReason: InferenceStopReason, promptTokens: Int, generatedTokens: Int,
                promptSeconds: Double, generationSeconds: Double) {
        self.text = text
        self.stopReason = stopReason
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.promptSeconds = promptSeconds
        self.generationSeconds = generationSeconds
    }
}

public struct InferenceTokenCountRequest: Codable, Sendable, Equatable {
    public var version: Int
    public var text: String

    public init(text: String) {
        self.version = InferenceWire.version
        self.text = text
    }
}

/// Every failure, typed. Service-side cases travel over XPC; the client adds the connection cases.
public enum InferenceError: Error, Codable, Sendable, Equatable {
    // Request validation (service and client)
    case unsupportedVersion(Int)
    case requestTooLarge(bytes: Int, limit: Int)
    case malformedRequest
    case emptyPrompt
    /// `tokens` is nil when the prompt was refused on its byte size before tokenizing.
    case promptTooLong(tokens: Int?, limit: Int)
    case maxTokensOutOfRange(requested: Int, limit: Int)
    case invalidParameter(String)
    case invalidGrammar
    // Model state (service)
    case badModelHandle(String)
    case modelLoadFailed
    case modelNotLoaded
    case busy
    case tokenizeFailed
    case generationFailed(code: Int)
    // Connection (client)
    /// The service crashed, was killed or the Mac slept while a call was in flight. Its model is gone;
    /// the next call reconnects, and the caller must load the model again.
    case interrupted
    /// The service could not be reached or the connection was invalidated.
    case serviceUnavailable
    /// The call exceeded its wall-clock budget; the service was stopped (PRD 8.4).
    case timedOut(seconds: Double)
    /// The client is shutting down or the caller's task was cancelled.
    case cancelled
    /// The Mac is going to sleep, so the running generation was stopped (PRD 8.4). The model stays
    /// loaded; retry after wake.
    case suspendedForSleep
}

/// Result envelope carried over XPC: a success value or a typed error.
public enum InferenceOutcome<Value: Codable & Sendable>: Codable, Sendable {
    case success(Value)
    case failure(InferenceError)
}

/// An empty success payload (`unload`, `cancel`).
public struct InferenceEmpty: Codable, Sendable, Equatable {
    public init() {}
}

/// Stop-sequence matching on raw UTF-8 bytes, so a stop split across tokens or a multi-byte
/// character split across tokens still matches.
public enum InferenceStopMatcher {
    /// Index in `output` where the earliest stop sequence starts, searching from `from` (callers pass
    /// the previous length minus the longest stop plus one, so only new text is scanned).
    public static func firstStop(in output: [UInt8], from: Int, stops: [[UInt8]]) -> Int? {
        guard !stops.isEmpty else { return nil }
        var start = max(0, from)
        while start < output.count {
            for stop in stops where !stop.isEmpty && start + stop.count <= output.count
                && output[start..<(start + stop.count)].elementsEqual(stop) {
                return start
            }
            start += 1
        }
        return nil
    }
}

/// Cheap structural checks on a GBNF grammar before it reaches llama's recursive parser.
public enum InferenceGrammarCheck {
    /// Deepest nesting of `(...)` groups, ignoring brackets inside `"..."` literals, `[...]`
    /// character classes and `#` comments.
    public static func nestingDepth(of grammar: String) -> Int {
        var depth = 0
        var deepest = 0
        var inString = false
        var inClass = false
        var inComment = false
        var escaped = false
        for byte in grammar.utf8 {
            if inComment {
                if byte == UInt8(ascii: "\n") { inComment = false }
                continue
            }
            if escaped { escaped = false; continue }
            if (inString || inClass) && byte == UInt8(ascii: "\\") { escaped = true; continue }
            if inString {
                if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            if inClass {
                if byte == UInt8(ascii: "]") { inClass = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["): inClass = true
            case UInt8(ascii: "#"): inComment = true
            case UInt8(ascii: "("):
                depth += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: ")"): depth = max(0, depth - 1)
            default: break
            }
        }
        return deepest
    }
}

public enum InferenceUTF8 {
    /// Drops a trailing, incomplete UTF-8 sequence (a multi-byte character cut by a stop sequence,
    /// `maxTokens` or a cancel), so the returned text never ends in a replacement character.
    public static func trimIncompleteTail(_ bytes: [UInt8]) -> [UInt8] {
        var index = bytes.count - 1
        var continuation = 0
        while index >= 0, continuation < 4, bytes[index] & 0xC0 == 0x80 {
            continuation += 1
            index -= 1
        }
        guard index >= 0 else { return bytes }
        let lead = bytes[index]
        let expected: Int
        switch lead {
        case 0x00...0x7F: expected = 1
        case 0xC0...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF7: expected = 4
        default: return bytes            // not a lead byte: invalid, leave it to the decoder
        }
        return continuation + 1 < expected ? Array(bytes[..<index]) : bytes
    }
}

/// The weights handle must be an open, read-only, regular file of at most `maxModelBytes` that
/// starts with the GGUF magic. Uses only `fstat`, `fcntl` and `pread` on the descriptor, never a
/// path. The client checks before connecting; the service checks again.
public enum InferenceWeightsCheck {
    public static func validate(fileDescriptor fd: Int32, limits: InferenceLimits = .service) throws(InferenceError) {
        guard fd >= 0 else { throw .badModelHandle("no file descriptor") }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw .badModelHandle("the handle is not open") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw .badModelHandle("not a regular file") }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, (flags & O_ACCMODE) == O_RDONLY else { throw .badModelHandle("the handle must be read-only") }
        guard info.st_size >= 32 else { throw .badModelHandle("file too small for a GGUF model") }
        guard Int64(info.st_size) <= limits.maxModelBytes else { throw .badModelHandle("model file too large") }
        var magic = [UInt8](repeating: 0, count: 4)
        let read = magic.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 4, 0) }
        guard read == 4, magic == Array("GGUF".utf8) else { throw .badModelHandle("not a GGUF file") }
    }
}

/// JSON coding with a size cap on decode, shared by both sides.
public enum InferenceCodec {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        // Encoding plain structs and enums of strings and numbers cannot fail; a failure is a bug,
        // so fall back to an empty payload, which the other side rejects as malformed.
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data, limit: Int) throws(InferenceError) -> T {
        guard data.count <= limit else { throw .requestTooLarge(bytes: data.count, limit: limit) }
        do { return try JSONDecoder().decode(type, from: data) } catch { throw .malformedRequest }
    }

    public static func outcome<T: Codable & Sendable>(_ body: () throws(InferenceError) -> T) -> Data {
        do { return encode(InferenceOutcome.success(try body())) } catch { return encode(InferenceOutcome<T>.failure(error)) }
    }
}
