import Foundation

/// The XPC interface of the `QalmInference.xpc` service embedded in qalm.app
/// (`Contents/XPCServices/QalmInference.xpc`, ONDEVICE-AGENT-PRD 4.9).
///
/// Every request and reply is JSON `Data` (see `InferenceMessages.swift`) and every reply is an
/// `InferenceOutcome`, so errors are typed. The only other argument type is the model's
/// `FileHandle`: the host opens the weights read-only and the descriptor moves across XPC; the
/// sandboxed service cannot open any path itself.
///
/// Reply blocks are `@Sendable`: NSXPCConnection calls them on its own queue, and a closure that
/// Swift 6 infers as main-actor isolated traps there (OD0 spike, gotcha G2).
@objc(QalmInferenceXPC) public protocol QalmInferenceXPC {
    /// Loads a GGUF model from `weights` with `params` (`InferenceLoadParams`). Replies with
    /// `InferenceOutcome<InferenceModelInfo>`. A loaded model is replaced.
    func loadModel(_ weights: FileHandle, params: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Runs one generation (`InferenceGenerateRequest`). Replies with
    /// `InferenceOutcome<InferenceGenerateResult>`. One generation at a time; a second gets `.busy`.
    func generate(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Counts the tokens of a text with the loaded model (`InferenceTokenCountRequest`). Replies with
    /// `InferenceOutcome<Int>`.
    func tokenCount(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Asks the running generation to stop at the next token. Replies at once with
    /// `InferenceOutcome<InferenceEmpty>`; the generation replies with its partial text and stop
    /// reason `.cancelled`.
    func cancelGeneration(reply: @escaping @Sendable (Data) -> Void)
    /// Stops any generation, frees the model, replies, and ends the service process: at once when the
    /// client then closes its connection (the service exits when its last connection closes), or
    /// after a short backstop delay if no new request arrives. Freeing the model alone leaves about
    /// 119 MB of Metal state resident (OD0 spike), so unloading means exiting; launchd starts a
    /// fresh process on the next call.
    func unload(reply: @escaping @Sendable (Data) -> Void)
}

public enum QalmInferenceXPCService {
    /// The service's bundle identifier, also its XPC service name.
    public static let serviceName = "dev.qalm.qalm.inference"

    /// The interface for both ends. Only Foundation's own secure-coding classes cross it (Data,
    /// FileHandle), so no class allow-list is needed.
    public static func makeInterface() -> NSXPCInterface {
        NSXPCInterface(with: QalmInferenceXPC.self)
    }
}
