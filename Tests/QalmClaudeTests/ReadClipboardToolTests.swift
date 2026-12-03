import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmClaude

/// A fake pasteboard for `read_clipboard`: the real one is never touched.
private final class FakeClipboard: Sendable {
    let snapshot: Mutex<ClipboardSnapshot>
    let reads = Mutex(0)
    init(_ snapshot: ClipboardSnapshot) { self.snapshot = Mutex(snapshot) }

    var tool: ReadClipboardTool {
        ReadClipboardTool { [self] in
            reads.withLock { $0 += 1 }
            return snapshot.withLock { $0 }
        }
    }
}

/// Built at run time so the source holds nothing that looks like a real key.
private let fakeToken = "gh" + "p_" + "aZ7" + String(repeating: "k3Q", count: 11)

@MainActor @Suite struct ReadClipboardToolTests {
    @Test func asksOnEveryCallAndNeverCachesConsent() async {
        let clipboard = FakeClipboard(ClipboardSnapshot(types: ["public.utf8-plain-text"], text: "hello"))
        let confirmer = FakeConfirmer(answers: [true, true, false, true])
        let env = TestEnvironment(confirmer: confirmer)
        let box = ToolBox(tools: [clipboard.tool], context: env.context)
        let input = Data("{}".utf8)
        #expect(await box.output(name: "read_clipboard", inputJSON: input) == .ok("hello"))
        #expect(await box.output(name: "read_clipboard", inputJSON: input) == .ok("hello"))
        // A decline after two approvals still stops the read: no consent was remembered.
        #expect(await box.output(name: "read_clipboard", inputJSON: input) == .declined)
        #expect(await box.output(name: "read_clipboard", inputJSON: input) == .ok("hello"))
        #expect(confirmer.requests.count == 4)
        #expect(confirmer.requests.allSatisfy { $0.style == .outward })
        #expect(clipboard.reads.withLock { $0 } == 3)
    }

    @Test func standardToolAsksEveryTime() throws {
        let tool = try #require(ToolBox.standardTools.first { type(of: $0).name == ReadClipboardTool.name })
        #expect(tool.policy(for: [:]) == .confirmEveryTime(.outward))
        #expect(!ReadClipboardTool().confirmation(for: [:]).message.contains("not be asked again"))
    }

    @Test func refusesEverySharedBlockedType() {
        for type in PasteboardPrivacy.blockedTypes {
            let output = ReadClipboardTool.output(for: ClipboardSnapshot(types: ["public.utf8-plain-text", type], text: "hunter2"))
            #expect(output.isError, "\(type)")
            #expect(!output.text.contains("hunter2"))
        }
    }

    @Test func redactsSecretsAndSaysSo() {
        let output = ReadClipboardTool.output(for: ClipboardSnapshot(types: ["public.utf8-plain-text"],
                                                                     text: "token: \(fakeToken) ok"))
        #expect(!output.isError)
        #expect(!output.text.contains(fakeToken))
        #expect(output.text.hasPrefix("token: [redacted GitHub token] ok"))
        #expect(output.text.contains("The originals were not sent"))
    }

    @Test func aSecretCutByTheCapLeavesNoFragment() {
        let padding = String(repeating: "x", count: ReadClipboardTool.maxCharacters - 10) + " "
        let output = ReadClipboardTool.output(for: ClipboardSnapshot(types: [], text: padding + fakeToken))
        #expect(!output.text.contains(String(fakeToken.prefix(9))))
        #expect(output.text.contains("The originals were not sent"))
    }

    @Test func plainTextPassesUnchangedAndIsCapped() {
        let snapshot = ClipboardSnapshot(types: ["public.utf8-plain-text"], text: "just a note")
        #expect(ReadClipboardTool.output(for: snapshot) == .ok("just a note"))
        #expect(ReadClipboardTool.output(for: ClipboardSnapshot(types: [], text: nil)) == .ok("The clipboard has no text."))
        let long = String(repeating: "word ", count: 10_000)
        let output = ReadClipboardTool.output(for: ClipboardSnapshot(types: [], text: long))
        #expect(output.text.count == ReadClipboardTool.maxCharacters)
    }
}
