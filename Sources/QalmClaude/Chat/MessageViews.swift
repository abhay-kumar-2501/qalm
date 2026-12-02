import QalmCore
import SwiftUI

/// A user message (spec 3.4): trailing bubble, accent at 0.16, a leading quote as a collapsible
/// blockquote, and a chip when a screenshot went with it.
struct UserMessageView: View {
    let entry: ChatModel.Entry
    /// Width of the transcript column; the bubble takes at most 78% of it.
    let columnWidth: CGFloat
    @State private var showsWholeQuote = false

    static let quoteLines = 4

    var body: some View {
        let parts = ChatPanelText.splitQuote(entry.text)
        HStack {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                if entry.hasImage {
                    Label("Screenshot attached", systemImage: "photo")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let quote = parts.quote {
                        QuoteBar(color: .accentColor) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quote).foregroundStyle(.secondary)
                                    .lineLimit(showsWholeQuote ? nil : Self.quoteLines)
                                if quote.split(separator: "\n", omittingEmptySubsequences: false).count > Self.quoteLines
                                    || quote.count > 280 {
                                    Button(showsWholeQuote ? "Show less" : "Show all") { showsWholeQuote.toggle() }
                                        .buttonStyle(.link).font(.caption)
                                }
                            }
                        }
                    }
                    if !parts.body.isEmpty { Text(parts.body) }
                }
                .font(.body)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .frame(maxWidth: max(160, columnWidth * 0.78), alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(entry.text)")
    }
}

/// "Thinking…" before the first token of a request.
struct ThinkingRow: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Thinking…").foregroundStyle(.secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// A notice: centred caption with a leading symbol; errors in red.
struct NoticeView: View {
    let text: String
    let isError: Bool

    var body: some View {
        Label(text, systemImage: isError ? "exclamationmark.triangle" : "info.circle")
            .font(.caption)
            .foregroundStyle(isError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

/// Empty conversation: sparkle, "Ask anything" and four suggestions that fill the composer.
struct EmptyChatView: View {
    var choose: (String) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkle")
                .font(.system(size: 32))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("Ask anything").font(.title3)
            Text("Ask about this Mac, or ask Claude to open an app, find a file or make a note.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            VStack(spacing: 8) {
                HStack(spacing: 8) { chip(0); chip(1) }
                HStack(spacing: 8) { chip(2); chip(3) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func chip(_ index: Int) -> some View {
        let suggestion = ChatPanelText.suggestions[index]
        return Button(suggestion) { choose(suggestion) }
            .buttonStyle(.bordered)
            .controlSize(.regular)
    }
}

/// One transcript entry.
struct EntryView: View {
    let entry: ChatModel.Entry
    let columnWidth: CGFloat
    let live: TelemetryLiveLink
    /// The reply still streaming: draws the dot after its last block.
    var streaming = false

    var body: some View {
        switch entry.role {
        case .user:
            UserMessageView(entry: entry, columnWidth: columnWidth)
        case .assistant:
            if entry.text.isEmpty {
                ThinkingRow()
            } else {
                MarkdownView(blocks: entry.blocks, streaming: streaming)
            }
        case .tool:
            if let call = entry.tool {
                ToolCardView(call: call, live: live)
            } else {
                NoticeView(text: entry.text, isError: entry.isError)
            }
        case .notice:
            NoticeView(text: entry.text, isError: entry.isError)
        }
    }
}
