import Foundation

/// Messages API client over `URLSession` with SSE streaming.
///
/// The API key is read from the Keychain for each request and only ever placed in the
/// `x-api-key` header. Nothing here logs request or response content.
///
/// Moved from QalmClaude to Core unchanged (spec 3.8) so Assist and Autopilot share it.
public actor AnthropicClient {
    public static let defaultEndpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// Retries for 429 and 529 before giving up.
    public static let maxRetries = 2

    public typealias Sleeper = @Sendable (Double) async throws -> Void

    private let secrets: any SecretStoring
    private let session: URLSession
    private let endpoint: URL
    private let sleeper: Sleeper

    public init(secrets: any SecretStoring, session: URLSession = AnthropicClient.makeSession(),
         endpoint: URL = AnthropicClient.defaultEndpoint,
         sleeper: @escaping Sleeper = { seconds in try await Task.sleep(for: .seconds(seconds)) }) {
        self.secrets = secrets
        self.session = session
        self.endpoint = endpoint
        self.sleeper = sleeper
    }

    /// How long a request may wait with no data before it fails. Streams carry pings, so a
    /// silent minute means the connection or the service is stuck, not that Claude is thinking.
    public static let idleTimeout: TimeInterval = 60
    /// The `.network` message for a request that timed out (the UI words it plainly).
    public static let timeoutMessage = "The request timed out."

    /// Ephemeral session: no cookies, no cache, a 60 s idle timeout (`idleTimeout`) and a
    /// 600 s cap on the whole response.
    public nonisolated static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 600
        config.timeoutIntervalForRequest = idleTimeout
        if let protocolClasses { config.protocolClasses = protocolClasses }
        return URLSession(configuration: config)
    }

    /// Streams one request. Ends after `.turnEnded` or `.failed`. Cancelling the consuming task
    /// cancels the HTTP request immediately.
    public nonisolated func stream(_ request: MessagesRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.run(request, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Builds the URLRequest. Internal so tests can check the encoding.
    public nonisolated func urlRequest(for request: MessagesRequest, apiKey: String) -> URLRequest {
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue(MessagesRequest.apiVersion, forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if let beta = request.betaHeader { r.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        r.httpBody = request.body.encoded()
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.httpShouldHandleCookies = false
        return r
    }

    private func run(_ request: MessagesRequest,
                     continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation) async {
        defer { continuation.finish() }
        let key: String
        do {
            guard let stored = try secrets.read(account: KeychainStore.anthropicAPIKeyAccount),
                  !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continuation.yield(.failed(.missingKey))
                return
            }
            key = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            continuation.yield(.failed(.missingKey))
            return
        }
        let urlRequest = urlRequest(for: request, apiKey: key)

        var attempt = 0
        while true {
            if Task.isCancelled { return }
            do {
                let (bytes, response) = try await session.bytes(for: urlRequest)
                guard let http = response as? HTTPURLResponse else {
                    continuation.yield(.failed(.invalidResponse("Not an HTTP response.")))
                    return
                }
                if http.statusCode == 200 {
                    var parser = SSEAccumulator()
                    for try await line in bytes.lines {
                        for event in parser.consume(line: line) { continuation.yield(event) }
                        if parser.isFinished { bytes.task.cancel(); return }
                    }
                    if Task.isCancelled { return }
                    continuation.yield(.failed(.network("The connection closed before the response finished.")))
                    return
                }
                if (http.statusCode == 429 || http.statusCode == 529), attempt < Self.maxRetries {
                    bytes.task.cancel()
                    let delay = Self.retryDelay(header: http.value(forHTTPHeaderField: "retry-after"), attempt: attempt)
                    attempt += 1
                    try await sleeper(delay)
                    continue
                }
                let body = try await Self.collect(bytes, limit: 64 * 1024)
                continuation.yield(.failed(Self.error(status: http.statusCode, body: body)))
                return
            } catch is CancellationError {
                return
            } catch let error as URLError where error.code == .cancelled {
                return
            } catch let error as URLError where error.code == .timedOut {
                if Task.isCancelled { return }
                continuation.yield(.failed(.network(Self.timeoutMessage)))
                return
            } catch {
                if Task.isCancelled { return }
                continuation.yield(.failed(.network((error as? URLError)?.localizedDescription ?? "The request failed.")))
                return
            }
        }
    }

    // MARK: Helpers (static so tests can call them)

    /// `retry-after` in seconds when present (capped at 60), otherwise 1 s, 2 s.
    public static func retryDelay(header: String?, attempt: Int) -> Double {
        if let header, let seconds = Double(header.trimmingCharacters(in: .whitespaces)), seconds >= 0 {
            return min(seconds, 60)
        }
        return pow(2, Double(attempt))
    }

    public static func error(status: Int, body: Data) -> ClaudeError {
        let parsed = try? JSON.parse(body)
        let type = parsed?["error"]?["type"]?.stringValue
        let message = parsed?["error"]?["message"]?.stringValue
            ?? HTTPURLResponse.localizedString(forStatusCode: status)
        if status == 401 { return .unauthorized(message) }
        return .api(status: status, type: type, message: message)
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }
}
