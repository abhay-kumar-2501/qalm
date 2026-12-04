import QalmCore
import SwiftUI

/// The chat header (spec 3.3, 44 pt): sparkle, "Claude", the conversation title; the model
/// picker, the cost pill, New, the More menu and Close.
struct ChatHeader: View {
    @Bindable var model: ChatModel
    var close: () -> Void
    @State private var showsUsage = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            sparkle
            Text("Claude").font(.headline).layoutPriority(2)
            if !model.title.isEmpty {
                Text(model.title)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(model.title)
            }
            Spacer(minLength: 8)
            modelPicker
            if model.hasUsage { costPill }
            Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless)
                .keyboardShortcut("n", modifiers: .command)
                .help("New chat (⌘N)")
                .accessibilityLabel("New chat")
            moreMenu
            PanelCloseButton()   // closes its window like Esc: fade out, focus back to the user's app
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    @ViewBuilder private var sparkle: some View {
        if reduceMotion && model.isBusy {
            ProgressView().controlSize(.small).frame(width: 16, height: 16)
                .accessibilityLabel("Claude is replying")
        } else {
            Image(systemName: "sparkle")
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.variableColor.iterative, isActive: model.isBusy && !reduceMotion)
                .accessibilityLabel(model.isBusy ? "Claude is replying" : "Claude")
        }
    }

    /// A menu, not a bare Picker, so each item can carry its id and prices as a subtitle while the
    /// button shows only "Opus" / "Haiku".
    private var modelPicker: some View {
        Menu {
            ForEach(ClaudeModel.chatModels) { option in
                Button { model.model = option } label: {
                    if option == model.model { Image(systemName: "checkmark") }
                    Text(option.displayName)
                    Text(ChatPanelText.modelSubtitle(option, table: model.priceTable))
                }
            }
        } label: {
            Text(model.model.displayName).font(.callout)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .disabled(model.isBusy)
        .help("Model for the next message")
        .accessibilityLabel("Model, \(model.model.displayName)")
    }

    private var costPill: some View {
        Button { showsUsage.toggle() } label: {
            Text(ChatPanelText.cost(model.cost))
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Estimated cost of this conversation")
        .accessibilityLabel("Estimated cost \(ChatPanelText.cost(model.cost))")
        .accessibilityHint("Shows token usage.")
        .popover(isPresented: $showsUsage, arrowEdge: .bottom) {
            UsagePopover(usage: model.usage, lastReply: model.lastReplyCost, conversation: model.cost,
                         openPriceTable: { showsUsage = false; model.openPriceTable() })
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Copy conversation as Markdown") { model.copyTranscript() }
                .disabled(model.entries.isEmpty)
            Divider()
            Button("Settings…") { model.openSettings() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }
}

/// Token sums and estimated cost (spec 3.3), 300 wide.
struct UsagePopover: View {
    let usage: Usage
    let lastReply: Double
    let conversation: Double
    var openPriceTable: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Usage").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Input", usage.inputTokens.formatted(), "Output", usage.outputTokens.formatted())
                row("Cache read", usage.cacheReadInputTokens.formatted(),
                    "Cache write", usage.cacheCreationInputTokens.formatted())
                row("Last reply", ChatPanelText.cost(lastReply), "Conversation", ChatPanelText.cost(conversation))
            }
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: usage.cacheReadShare)
                    .accessibilityLabel("Prompt from cache")
                    .accessibilityValue(ChatPanelText.cacheShare(usage))
                Text(ChatPanelText.cacheShare(usage)).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Estimated from the price table in Settings › Background tasks.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open price table…", action: openPriceTable).buttonStyle(.link).font(.caption)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func row(_ l1: String, _ v1: String, _ l2: String, _ v2: String) -> some View {
        GridRow {
            Text(l1).foregroundStyle(.secondary)
            Text(v1).monospacedDigit().gridColumnAlignment(.trailing)
            Text(l2).foregroundStyle(.secondary)
            Text(v2).monospacedDigit().gridColumnAlignment(.trailing)
        }
        .font(.callout)
    }
}
