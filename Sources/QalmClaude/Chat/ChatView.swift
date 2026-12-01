import QalmCore
import SwiftUI

/// What the chat panel says; kept out of the views so tests can read it.
enum ChatPanelText {
    static let hints = "↩ Send · ⇧↩ New line · ⌘N New chat · Esc Close"
    static let privacyHint = "Sent to Anthropic only when you send"
    static let followDistance: CGFloat = 40
    static let suggestions = ["Why is my Mac warm?", "What is using the battery?", "Find a file…", "Make a note…"]

    /// `$0.083`, the format `TaskLog.cost` uses.
    static func cost(_ dollars: Double) -> String { String(format: "$%.3f", dollars) }

    /// "claude-opus-5-5 · $4.00 / $20.00 per MTok" from the price table.
    static func modelSubtitle(_ model: ClaudeModel, table: AutopilotPriceTable) -> String {
        let row = table.price(for: model.rawValue)
        return "\(model.rawValue) · \(price(row.inputPerMTok)) / \(price(row.outputPerMTok)) per MTok"
    }

    static func price(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }

    /// "68% of the prompt came from cache".
    static func cacheShare(_ usage: Usage) -> String {
        "\(Int((usage.cacheReadShare * 100).rounded()))% of the prompt came from cache"
    }

    @MainActor static func pendingMessage(_ model: ChatModel) -> String {
        if model.pending == .continueCutOff { return "The reply was cut off." }
        return model.entries.last(where: { $0.role == .notice && $0.isError })?.text ?? "The request failed."
    }

    /// Whether the reader is within 40 pt of the bottom of the transcript.
    static func isNearBottom(contentHeight: CGFloat, offset: CGFloat, visibleHeight: CGFloat) -> Bool {
        contentHeight - offset - visibleHeight <= followDistance
    }

    /// Splits a message into its leading quoted block (`> ` lines, as `QuotedBlock.make` writes
    /// them) and the rest.
    static func splitQuote(_ text: String) -> (quote: String?, body: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let quoted = lines.prefix { $0.hasPrefix(">") }
        guard !quoted.isEmpty else { return (nil, text) }
        let quote = quoted.map { line -> String in
            var s = line.dropFirst()
            if s.hasPrefix(" ") { s = s.dropFirst() }
            return String(s)
        }.joined(separator: "\n")
        let body = lines.dropFirst(quoted.count).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (quote, body)
    }

    static func keyTitle(_ state: ChatModel.KeyState) -> String {
        state == .rejected ? "The API key was rejected" : "Add an API key"
    }

    static let keyExplanation = "Claude needs an Anthropic API key. It is stored only in your login Keychain. Nothing is sent until a key is saved."
}

/// The chat panel (spec 3): header, transcript, pending bar and composer on the window's glass.
struct ChatView: View {
    @Bindable var model: ChatModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(model: model, close: close)
            Divider()
            switch model.keyState {
            case .missing, .rejected:
                KeyPromptView(model: model)
            case .unknown, .present:
                TranscriptView(model: model, choose: { model.input = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.pending != .none {
                    PendingBar(model: model)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .frame(maxWidth: TranscriptView.columnMaxWidth + 24)
                }
                ComposerView(model: model)
                    .frame(maxWidth: TranscriptView.columnMaxWidth + 24)
            }
        }
        .frame(minWidth: 400, minHeight: 420)
        .environment(\.claudeCopy, { [weak model] text in model?.copy(text) })
        .environment(\.openTelemetry, { [weak model] in model?.openTelemetry() })
    }
}

/// Missing or rejected key (spec 3.7).
struct KeyPromptView: View {
    @Bindable var model: ChatModel

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "key")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(ChatPanelText.keyTitle(model.keyState)).font(.title3)
            Text(ChatPanelText.keyExplanation)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("sk-ant-…", text: $model.keyEntry)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit { model.saveKey() }
                .accessibilityLabel("API key")
            Button("Save") { model.saveKey() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.keyEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            if let error = model.keyError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Button("Open Settings…") { model.openSettings() }.buttonStyle(.link)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
