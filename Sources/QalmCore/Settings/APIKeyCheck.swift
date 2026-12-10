import Foundation

/// What a check of an Anthropic API key found.
public enum APIKeyCheckResult: Sendable, Equatable {
    /// The text does not look like an Anthropic key (it should start with `sk-ant-`). No request was made.
    case badFormat
    /// Anthropic accepted the key.
    case works
    /// Anthropic answered and refused the key.
    case rejected
    /// Anthropic answered with "too many requests" or a server error. The key may be fine.
    case busy
    /// No usable answer: offline, timed out, or Anthropic was busy. The key itself may be fine.
    case unreachable

    /// The plain sentence Settings shows.
    public var message: String {
        switch self {
        case .badFormat: "That doesn't look like an Anthropic key. Keys start with sk-ant-."
        case .works: "Key works"
        case .rejected: "Anthropic rejected this key"
        case .busy: "Anthropic is busy. Try again later."
        case .unreachable: "Couldn't reach Anthropic — check your connection"
        }
    }
}

/// Checks a key with one cheap call: `GET /v1/models` costs no tokens. The key goes only into the
/// `x-api-key` header; it is never logged and never part of an error message.
public struct APIKeyChecker: Sendable {
    public typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let modelsURL = URL(string: "https://api.anthropic.com/v1/models")!
    public static let apiVersion = "2023-06-01"
    public static let keysPage = URL(string: "https://console.anthropic.com/settings/keys")!
    public static let keyPrefix = "sk-ant-"

    private let load: Loader

    /// `load` is `URLSession` in the app and a canned answer in tests (no test touches the network).
    public init(load: @escaping Loader = APIKeyChecker.liveLoader) {
        self.load = load
    }

    public static let liveLoader: Loader = { request in
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    public static func looksLikeKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix(keyPrefix) && trimmed.count > keyPrefix.count
    }

    public static func request(for key: String) -> URLRequest {
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 15
        return request
    }

    public func check(_ key: String) async -> APIKeyCheckResult {
        guard Self.looksLikeKey(key) else { return .badFormat }
        do {
            let (_, response) = try await load(Self.request(for: key))
            guard let http = response as? HTTPURLResponse else { return .unreachable }
            switch http.statusCode {
            case 200..<300: return .works
            case 401, 403: return .rejected
            case 429, 500..<600: return .busy
            default: return .unreachable
            }
        } catch {
            return .unreachable
        }
    }
}
