import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmClaude

/// Renders the Claude panel's real views to PNG files for design review
/// (`QALM_CLAUDE_SNAPSHOTS=<dir> scripts/test.sh --filter ClaudeSnapshotRenders`). Off unless the
/// variable is set; it asserts nothing about pixels. The window background stands in for the
/// Liquid Glass the panel draws on screen (glass does not render offscreen).
/// `scripts/render.sh --baseline` also runs it, writing `baseline/claude/...` and
/// `baseline/selection/...` through the render kit (both appearances from each light call).
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_CLAUDE_SNAPSHOTS"] != nil
                           || Render.baselineEnabled), .serialized)
struct ClaudeSnapshotRenders {
    /// Legacy file name to baseline surface and state; names not listed have no baseline.
    static let baselineStates: [String: (SurfaceID, String)] = [
        "chat-empty": (.claude, "empty"), "chat-conversation": (.claude, "conversation"),
        "chat-streaming": (.claude, "streaming"), "chat-key-prompt": (.claude, "no-key"),
        "chat-cut-off": (.claude, "cut-off"), "usage-popover": (.claude, "usage"),
        "selection-choosing": (.selection, "choosing"), "selection-changes": (.selection, "changes"),
    ]

    func render<V: View>(_ view: V, size: CGSize, name: String, dark: Bool = false) async throws {
        if !dark, let (id, state) = Self.baselineStates[name] {
            try Render.baseline(view, id: id, state: state, size: size, settle: 0.4, maxBytes: 600_000)
        }
        guard let path = ProcessInfo.processInfo.environment["QALM_CLAUDE_SNAPSHOTS"] else { return }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let root = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))      // onAppear, scroll anchoring, live values
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            Issue.record("no bitmap: \(name)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("encode failed: \(name)")
            return
        }
        try png.write(to: dir.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }

    static let reply = """
    ## Why it is warm

    The SoC is at **58 °C**, which is normal for a sustained load. Two things stand out:

    1. `WindowServer` is using about 18% CPU.
    2. Memory pressure is high, so the Mac is swapping.

    | Process | CPU | Memory |
    |:--|--:|--:|
    | WindowServer | 18% | 1.2 GB |
    | Safari | 9% | 3.4 GB |

    To see the top processes yourself:

    ```bash
    # the five busiest processes
    top -l 1 -o cpu -n 5
    ```

    - [x] Read the sensors
    - [ ] Close unused Safari tabs
    """

    func conversation() -> ChatModel {
        let env = TestEnvironment()
        let hub = FakeSensorHub()
        hub.publish("memory.pressure", .number(88))
        hub.publish("thermal.soc", .number(56))
        hub.publish("battery.temp", .number(40))
        env.context.sensors = hub
        let (client, _) = makeClient([])
        var clock = Date(timeIntervalSince1970: 1_000)
        let chat = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                             scheduler: ManualScheduler(), now: { clock })
        chat.refreshState()
        chat.entries = [ChatModel.Entry(role: .user, text: "Why is my Mac warm?")]
        chat.handle(.requestStarted)
        chat.handle(.textDelta("Let me read the sensors."))
        chat.handle(.toolStarted(id: "t1", name: "read_telemetry", inputJSON: Data(#"{"categories":""}"#.utf8)))
        clock = clock.addingTimeInterval(0.4)
        chat.handle(.toolFinished(id: "t1", name: "read_telemetry", isError: false, output: SnapshotFixture.json))
        chat.handle(.usage(Usage(inputTokens: 1_800, outputTokens: 220, cacheReadInputTokens: 3_900,
                                 cacheCreationInputTokens: 0), model: .opus))
        chat.handle(.requestStarted)
        chat.handle(.toolStarted(id: "t2", name: "open_app", inputJSON: Data(#"{"name":"Activity Monitor"}"#.utf8)))
        clock = clock.addingTimeInterval(0.2)
        chat.handle(.toolFinished(id: "t2", name: "open_app", isError: false, output: "Opened Activity Monitor."))
        chat.handle(.requestStarted)
        chat.handle(.textDelta(Self.reply))
        chat.handle(.usage(Usage(inputTokens: 600, outputTokens: 640, cacheReadInputTokens: 5_400,
                                 cacheCreationInputTokens: 300), model: .opus))
        chat.telemetryLive.setPanelVisible(true)
        return chat
    }

    @Test func renderChat() async throws {
        let (empty, _) = ChatPanelSmokeTests.chat()
        try await render(ChatView(model: empty, close: {}), size: ClaudeFeature.chatSize, name: "chat-empty")

        try await render(ChatView(model: conversation(), close: {}), size: CGSize(width: 480, height: 1060),
                         name: "chat-conversation")
        try await render(ChatView(model: conversation(), close: {}), size: CGSize(width: 480, height: 1060),
                         name: "chat-conversation-dark", dark: true)
        try await render(ChatView(model: conversation(), close: {}), size: ClaudeFeature.chatSize,
                         name: "chat-panel-640")

        let streaming = conversation()
        streaming.isBusy = true
        streaming.handle(.requestStarted)
        streaming.entries.append(ChatModel.Entry(role: .user, text: "> The SoC is at 58 °C, which is normal for a sustained load.\n\nIs that hot for an M4?"))
        streaming.handle(.requestStarted)
        streaming.handle(.textDelta("No. Apple silicon runs up to about 100 °C before it slows down, so"))
        streaming.flushDeltas()
        try await render(ChatView(model: streaming, close: {}), size: ClaudeFeature.chatSize, name: "chat-streaming")

        let (missing, _) = ChatPanelSmokeTests.chat(key: nil)
        try await render(ChatView(model: missing, close: {}), size: ClaudeFeature.chatSize, name: "chat-key-prompt")

        let cut = conversation()
        cut.pending = .continueCutOff
        try await render(ChatView(model: cut, close: {}), size: ClaudeFeature.chatSize, name: "chat-cut-off")
    }

    @Test func renderUsagePopover() async throws {
        let chat = conversation()
        try await render(UsagePopover(usage: chat.usage, lastReply: chat.lastReplyCost, conversation: chat.cost,
                                      openPriceTable: {}),
                         size: CGSize(width: 300, height: 250), name: "usage-popover")
    }

    @Test func renderSelection() async throws {
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(Transcripts.plainText(["They're going home after the meeting, ",
                                                                            "and they will bring their reports."]))])
        let model = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        model.load(.success(CapturedSelection(text: "There going home after the meeting, and they will bring there reports.",
                                              source: .accessibility, element: nil, targetApp: nil)), hasKey: true)
        try await render(SelectionView(model: model), size: CGSize(width: 440, height: 196), name: "selection-choosing")
        model.run(.fixGrammar)
        await waitUntil { model.phase == .done }
        model.showsChanges = true
        try await render(SelectionView(model: model), size: CGSize(width: 440, height: 330), name: "selection-changes")
        try await render(SelectionView(model: model), size: CGSize(width: 440, height: 330), name: "selection-changes-dark",
                         dark: true)
    }
}
