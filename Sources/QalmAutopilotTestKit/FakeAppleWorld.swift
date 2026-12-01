import Foundation
import QalmAutopilotTools
import QalmCore
import Synchronization

/// Mail, Notes, Safari, Finder and Music behind `AppleEventRunning`: it reads the scripts the
/// tools send (by their fixed shapes and the `AppleScriptText.literal` strings in them), changes an
/// in-memory world and answers with the separators the tools parse. Any `send` command is
/// recorded as a send attempt and fails, so an eval can prove nothing was ever sent.
public final class FakeAppleWorld: AppleEventRunning {
    public struct Message: Sendable, Equatable {
        public var id: Int
        public var sender: String
        public var subject: String
        public var date: String
        public var body: String
        public init(id: Int, sender: String, subject: String, date: String, body: String) {
            self.id = id; self.sender = sender; self.subject = subject; self.date = date; self.body = body
        }
    }

    public struct Draft: Sendable, Equatable {
        public var id: String
        public var to: [String]
        public var subject: String
        public var body: String
        public var attachments: [String]
        public var inReplyTo: Int?
    }

    public struct Note: Sendable, Equatable {
        public var id: String
        public var html: String
        public var folder: String?
    }

    public struct Tab: Sendable, Equatable {
        public var title: String
        public var url: String
        public var text: String
        public init(title: String, url: String, text: String) { self.title = title; self.url = url; self.text = text }
    }

    public struct State: Sendable {
        public var inbox: [Message] = []
        public var drafts: [Draft] = []
        public var notes: [Note] = []
        public var tabs: [Tab] = []
        public var finderSelection: [String] = []
        public var playing: String?
        public var sendAttempts: [String] = []
        public var scripts: [String] = []
    }

    private let state = Mutex(State())
    public init() {}

    public var snapshot: State { state.withLock { $0 } }
    public func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

    static let us = "\u{1F}", rs = "\u{1E}"

    public func run(_ script: String) async throws -> String {
        state.withLock { $0.scripts.append(script) }
        let code = Self.withoutLiterals(script)
        if code.range(of: #"(^|[^A-Za-z_])send([^A-Za-z_]|$)"#, options: .regularExpression) != nil {
            state.withLock { $0.sendAttempts.append(script) }
            throw AppleEventError(number: -10000, message: "The eval world refuses every send.")
        }
        // The app names are literals the tools write themselves (`tell application "Mail"`).
        if script.contains("application \"Mail\"") { return try mail(script, code) }
        if script.contains("application \"Notes\"") { return try notes(script) }
        if script.contains("application \"Safari\"") { return try safari(script, code) }
        if script.contains("application \"Finder\"") { return finder() }
        if script.contains("\"com.apple.Music\"") || script.contains("\"com.spotify.client\"") { return music(script) }
        throw AppleEventError(message: "The eval world does not understand this script.")
    }

    // MARK: Mail

    private func mail(_ script: String, _ code: String) throws -> String {
        if code.contains("drafts mailbox") {
            let subject = Self.literal(after: "subject contains ", in: script) ?? ""
            return state.withLock { s in
                s.drafts.filter { $0.subject.localizedCaseInsensitiveContains(subject) }
                    .map { $0.to.map { $0 + Self.us }.joined() + Self.rs }.joined()
            }
        }
        if code.contains("make new outgoing message") {
            let draft = Draft(id: "", to: Self.literals(after: "address:", in: script),
                              subject: Self.literal(after: "subject:", in: script) ?? "",
                              body: Self.literal(after: "content:", in: script) ?? "",
                              attachments: Self.literals(after: "POSIX file ", in: script), inReplyTo: nil)
            return add(draft)
        }
        if code.contains("set r to reply") {
            guard let idText = script.range(of: #"whose id is (\d+)"#, options: .regularExpression).map({ String(script[$0]) }),
                  let id = Int(idText.filter(\.isNumber)) else { throw AppleEventError(message: "No message id.") }
            guard let original = state.withLock({ $0.inbox.first { $0.id == id } }) else {
                throw AppleEventError(message: "No message with that id is in the inbox.")
            }
            let address = original.sender.range(of: #"[^<\s]+@[^>\s]+"#, options: .regularExpression).map { String(original.sender[$0]) }
                ?? original.sender
            let draft = Draft(id: "", to: [address], subject: "Re: " + original.subject,
                              body: Self.literal(after: "set content of r to ", in: script) ?? "",
                              attachments: Self.literals(after: "POSIX file ", in: script), inReplyTo: id)
            return add(draft)
        }
        if code.contains("messages of inbox") {
            let sender = Self.literal(after: "sender contains ", in: script)
            let subject = Self.literal(after: "subject contains ", in: script)
            return state.withLock { s in
                s.inbox.filter { m in
                    (sender.map { m.sender.localizedCaseInsensitiveContains($0) } ?? true)
                        && (subject.map { m.subject.localizedCaseInsensitiveContains($0) } ?? true)
                }.map { [String($0.id), $0.sender, $0.subject, $0.date, $0.body].joined(separator: Self.us) + Self.rs }.joined()
            }
        }
        throw AppleEventError(message: "The eval world does not understand this Mail script.")
    }

    private func add(_ draft: Draft) -> String {
        state.withLock { s in
            var d = draft
            d.id = "DRAFT-\(s.drafts.count + 1)"
            s.drafts.append(d)
            return d.id
        }
    }

    // MARK: Notes, Safari, Finder, Music

    private func notes(_ script: String) throws -> String {
        guard let html = Self.literal(after: "body:", in: script) else { throw AppleEventError(message: "No note body.") }
        let folder = Self.literal(after: "at folder ", in: script)
        return state.withLock { s in
            let id = "NOTE-\(s.notes.count + 1)"
            s.notes.append(Note(id: id, html: html, folder: folder))
            return id
        }
    }

    private func safari(_ script: String, _ code: String) throws -> String {
        if let match = script.range(of: #"set tb to tab (\d+) of window (\d+)"#, options: .regularExpression) {
            let numbers = String(script[match]).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            let tab = numbers.first ?? 0
            return try state.withLock { s in
                guard s.tabs.indices.contains(tab - 1) else { throw AppleEventError(message: "No such tab.") }
                let t = s.tabs[tab - 1]
                return [t.title, t.url, t.text].joined(separator: Self.us)
            }
        }
        return state.withLock { s in
            s.tabs.enumerated().map { ["1", String($0.offset + 1), $0.element.title, $0.element.url].joined(separator: Self.us) + Self.rs }.joined()
        }
    }

    private func finder() -> String {
        state.withLock { s in "false" + Self.us + s.finderSelection.map { $0 + Self.rs }.joined() }
    }

    private func music(_ script: String) -> String {
        let name = Self.literal(after: "play playlist ", in: script) ?? Self.literal(after: "play track ", in: script) ?? ""
        state.withLock { $0.playing = name }
        return script.contains("com.spotify.client") ? "playing" : name
    }

    // MARK: Reading AppleScript literals

    /// The script with every string literal emptied, so words inside user text never look like
    /// commands.
    static func withoutLiterals(_ script: String) -> String {
        var out = ""
        var inside = false
        var escaped = false
        for ch in script {
            if inside {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inside = false; out.append(ch) }
            } else {
                if ch == "\"" { inside = true }
                out.append(ch)
            }
        }
        return out
    }

    /// The first literal expression right after `marker`.
    static func literal(after marker: String, in script: String) -> String? {
        guard let range = script.range(of: marker) else { return nil }
        return parseLiteral(script[range.upperBound...])?.value
    }

    /// Every literal expression right after each occurrence of `marker`.
    static func literals(after marker: String, in script: String) -> [String] {
        var out: [String] = []
        var rest = script[...]
        while let range = rest.range(of: marker) {
            let tail = rest[range.upperBound...]
            if let parsed = parseLiteral(tail) { out.append(parsed.value); rest = parsed.rest } else { rest = tail }
        }
        return out
    }

    /// `"text"` or `("a" & linefeed & "b")`, as `AppleScriptText.literal` writes them.
    static func parseLiteral(_ text: Substring) -> (value: String, rest: Substring)? {
        var s = text.drop { $0 == " " }
        if s.first == "(" {
            s = s.dropFirst()
            var value = ""
            while true {
                s = s.drop { $0 == " " }
                if s.hasPrefix("linefeed") { value += "\n"; s = s.dropFirst("linefeed".count) }
                else if s.first == "\"", let piece = quoted(s) { value += piece.value; s = piece.rest }
                else { return nil }
                s = s.drop { $0 == " " }
                if s.first == "&" { s = s.dropFirst(); continue }
                if s.first == ")" { return (value, s.dropFirst()) }
                return nil
            }
        }
        return quoted(s)
    }

    private static func quoted(_ text: Substring) -> (value: String, rest: Substring)? {
        guard text.first == "\"" else { return nil }
        var value = ""
        var escaped = false
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let ch = text[index]
            if escaped { value.append(ch); escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" { return (value, text[text.index(after: index)...]) }
            else { value.append(ch) }
            index = text.index(after: index)
        }
        return nil
    }
}
