import AppKit
import Foundation
import SwiftUI
import Synchronization
@testable import QalmClaude
import QalmCore

// MARK: SSE transcripts

/// Builds an SSE body the way the API sends it: `event:` line, `data:` line, blank line.
func sse(_ events: [String]) -> Data {
    var out = ""
    for json in events {
        let type = (try? JSON.parse(json))?["type"]?.stringValue ?? "unknown"
        out += "event: \(type)\ndata: \(json)\n\n"
    }
    return Data(out.utf8)
}

enum Transcripts {
    static func messageStart(model: String = "claude-opus-5-5") -> String {
        #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","model":"\#(model)","content":[],"stop_reason":null,"usage":{"input_tokens":25,"output_tokens":1,"cache_read_input_tokens":10}}}"#
    }
    static func messageDelta(_ stop: String, output: Int = 12) -> String {
        #"{"type":"message_delta","delta":{"stop_reason":"\#(stop)","stop_sequence":null},"usage":{"output_tokens":\#(output)}}"#
    }
    static let messageStop = #"{"type":"message_stop"}"#
    static let ping = #"{"type":"ping"}"#

    static func textBlock(_ index: Int, _ parts: [String]) -> [String] {
        [#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"text","text":""}}"#]
            + parts.map { part in
                let escaped = JSON.string(part).encodedString
                return #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":\#(escaped)}}"#
            }
            + [#"{"type":"content_block_stop","index":\#(index)}"#]
    }

    static func thinkingBlock(_ index: Int) -> [String] {
        [#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
         #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"thinking_delta","thinking":""}}"#,
         #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"signature_delta","signature":"EqQBCgIYAh"}}"#,
         #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"signature_delta","signature":"IkCx9Z"}}"#,
         #"{"type":"content_block_stop","index":\#(index)}"#]
    }

    static func toolBlock(_ index: Int, id: String, name: String, inputParts: [String]) -> [String] {
        [#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}}"#]
            + inputParts.map { part in
                let escaped = JSON.string(part).encodedString
                return #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"input_json_delta","partial_json":\#(escaped)}}"#
            }
            + [#"{"type":"content_block_stop","index":\#(index)}"#]
    }

    static func plainText(_ text: [String] = ["Hello", ", world"]) -> [String] {
        [messageStart(), ping] + textBlock(0, text) + [messageDelta("end_turn"), messageStop]
    }

    static func oneTool(id: String = "toolu_1", name: String = "open_app", input: [String] = [#"{"name": "#, #""Safari"}"#]) -> [String] {
        [messageStart()] + thinkingBlock(0) + textBlock(1, ["Opening it."])
            + toolBlock(2, id: id, name: name, inputParts: input)
            + [messageDelta("tool_use"), messageStop]
    }

    static func twoTools() -> [String] {
        [messageStart()] + textBlock(0, ["Doing both."])
            + toolBlock(1, id: "toolu_a", name: "open_app", inputParts: [#"{"name":"Safari"}"#])
            + toolBlock(2, id: "toolu_b", name: "search_files", inputParts: [#"{"query":"#, #""report","limit":5}"#])
            + [messageDelta("tool_use"), messageStop]
    }

    static func maxTokens() -> [String] {
        [messageStart()] + textBlock(0, ["This is a long answer that"])
            + toolBlock(1, id: "toolu_cut", name: "create_note", inputParts: [#"{"title":"x","bo"#])
            + [messageDelta("max_tokens"), messageStop]
    }

    static func refusal() -> [String] {
        [messageStart()] + textBlock(0, ["Partial"])
            + toolBlock(1, id: "toolu_r", name: "open_app", inputParts: [#"{"name":"Ter"#])
            + [#"{"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber","explanation":null}},"usage":{"output_tokens":3}}"#,
               messageStop]
    }

    static func midStreamError() -> [String] {
        [messageStart()] + Array(textBlock(0, ["Partial"]).dropLast())
            + [#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]
    }

    static func pauseTurn() -> [String] {
        [messageStart()] + textBlock(0, ["Still working"]) + [messageDelta("pause_turn"), messageStop]
    }
}

// MARK: Mock URL protocol

/// Serves queued responses per host, so parallel tests do not share state.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data
        /// When set, the request fails with this error instead of answering.
        var failure: URLError.Code? = nil
    }

    final class Script: Sendable {
        let queue: Mutex<[Response]>
        let requests = Mutex<[URLRequest]>([])
        let bodies = Mutex<[Data]>([])
        init(_ responses: [Response]) { queue = Mutex(responses) }

        var requestCount: Int { requests.withLock { $0.count } }
        var bodyJSON: [JSON] { bodies.withLock { $0 }.compactMap { try? JSON.parse($0) } }
    }

    static let scripts = Mutex<[String: Script]>([:])

    /// Registers responses under a fresh host and returns the endpoint to use.
    static func register(_ responses: [Response]) -> (URL, Script) {
        let host = "mock-\(UUID().uuidString.lowercased()).test"
        let script = Script(responses)
        scripts.withLock { $0[host] = script }
        return (URL(string: "https://\(host)/v1/messages")!, script)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let script = Self.scripts.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        script.requests.withLock { $0.append(request) }
        script.bodies.withLock { $0.append(Self.body(of: request)) }
        let response = script.queue.withLock { q -> Response? in q.isEmpty ? nil : q.removeFirst() }
        guard let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        if let failure = response.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1",
                                   headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

func streamResponse(_ events: [String]) -> MockURLProtocol.Response {
    MockURLProtocol.Response(status: 200, headers: ["content-type": "text/event-stream"], body: sse(events))
}

struct FakeSecrets: SecretStoring {
    var key: String?
    func read(account: String) throws -> String? { key }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

struct Counts: Equatable, Sendable { var reads = 0; var exists = 0 }

/// Secret store that counts value reads separately from presence checks.
final class CountingSecrets: SecretStoring {
    let key: Mutex<String?>
    let counts = Mutex(Counts())
    init(key: String?) { self.key = Mutex(key) }
    func read(account: String) throws -> String? {
        counts.withLock { $0.reads += 1 }
        return key.withLock { $0 }
    }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
    func exists(account: String) -> Bool {
        counts.withLock { $0.exists += 1 }
        return key.withLock { $0 } != nil
    }
}

final class SleepRecorder: Sendable {
    let delays = Mutex<[Double]>([])
    var sleeper: AnthropicClient.Sleeper { { [self] seconds in delays.withLock { $0.append(seconds) } } }
}

func makeClient(_ responses: [MockURLProtocol.Response], key: String? = "sk-test-key",
                sleeper: SleepRecorder = SleepRecorder()) -> (AnthropicClient, MockURLProtocol.Script) {
    let (endpoint, script) = MockURLProtocol.register(responses)
    let session = AnthropicClient.makeSession(protocolClasses: [MockURLProtocol.self])
    return (AnthropicClient(secrets: FakeSecrets(key: key), session: session, endpoint: endpoint, sleeper: sleeper.sleeper), script)
}

func collect(_ stream: AsyncThrowingStream<StreamEvent, Error>) async -> [StreamEvent] {
    var out: [StreamEvent] = []
    do { for try await e in stream { out.append(e) } } catch {}
    return out
}

// MARK: Fake AppContext

@MainActor final class FakeConfirmer: ConfirmationPresenting {
    var answers: [Bool]
    var defaultAnswer: Bool
    private(set) var requests: [ConfirmationRequest] = []
    init(answers: [Bool] = [], defaultAnswer: Bool = false) {
        self.answers = answers
        self.defaultAnswer = defaultAnswer
    }
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answers.isEmpty ? defaultAnswer : answers.removeFirst()
    }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    var declared: [HotkeyDescriptor] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { declared.append(descriptor) }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakePermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .denied }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    var isVisible = false
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) { isVisible = true }
    func hide() { isVisible = false }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    var posted: [SyntheticKeystroke] = []
    func post(_ keystroke: SyntheticKeystroke) throws { posted.append(keystroke) }
}

@MainActor final class FakeFileSearch: FileSearching {
    var hits: [FileHit] = []
    var predicates: [String] = []
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] {
        predicates.append(predicate)
        return Array(hits.prefix(limit))
    }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor struct TestEnvironment {
    let context: AppContext
    let confirmer: FakeConfirmer
    let fileSearch: FakeFileSearch
    let settings: FakeSettings
    let hotkeys: FakeHotkeys
    let notices = RecordingNoticePresenter()
    let activities = ActivityCenter()

    init(confirmer: FakeConfirmer = FakeConfirmer(), key: String? = "sk-test-key", secrets: (any SecretStoring)? = nil) {
        self.confirmer = confirmer
        fileSearch = FakeFileSearch()
        settings = FakeSettings()
        hotkeys = FakeHotkeys()
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: secrets ?? FakeSecrets(key: key),
                             permissions: FakePermissions(), commandBar: FakeCommandBar(), confirm: confirmer,
                             keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(), fileSearch: fileSearch,
                             power: FakePower(), log: Log(), activities: activities, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }
}

/// Counts runs per tool name.
@MainActor final class RunLog {
    var runs: [String] = []
}

/// A configurable tool for loop and policy tests.
struct FakeTool: ClaudeTool {
    static let name = "fake_tool"
    static let description = "Test tool"
    static let parameters = [ToolParameter(name: "value", kind: .string, description: "A value.", required: true)]
    let fixedPolicy: ToolPolicy
    let log: RunLog

    func policy(for input: [String: JSON]) -> ToolPolicy { fixedPolicy }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        log.runs.append(input["value"]?.stringValue ?? "")
        return .ok("ran \(input["value"]?.stringValue ?? "")")
    }
}

/// `open_app`-named stand-in so transcripts can use real tool names without side effects.
struct StubOpenApp: ClaudeTool {
    static let name = "open_app"
    static let description = "Stub"
    static let parameters = [ToolParameter(name: "name", kind: .string, description: "App.", required: true)]
    let log: RunLog
    func policy(for input: [String: JSON]) -> ToolPolicy { .auto }
    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        log.runs.append("open_app:\(input["name"]?.stringValue ?? "")")
        return .ok("Opened \(input["name"]?.stringValue ?? "").")
    }
}

struct StubCreateNote: ClaudeTool {
    static let name = "create_note"
    static let description = "Stub"
    static let parameters = [ToolParameter(name: "title", kind: .string, description: "T", required: true),
                             ToolParameter(name: "body", kind: .string, description: "B", required: true)]
    let log: RunLog
    func policy(for input: [String: JSON]) -> ToolPolicy { .confirmEveryTime(.normal) }
    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        log.runs.append("create_note")
        return .ok("Created.")
    }
}
