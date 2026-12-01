import QalmCore
import SwiftUI

/// What the chat header and footer say; kept out of the view so tests can read it.
enum ChatPanelText {
    static let keyHints: [HUDKeyHint] = [
        HUDKeyHint(keys: ["↩"], action: "SEND"),
        HUDKeyHint(keys: ["⌘", "N"], action: "NEW"),
        HUDKeyHint(keys: ["⌘", "."], action: "STOP"),
        HUDKeyHint(keys: ["Esc"], action: "CLOSE"),
    ]

    static func stateChip(keyState: ChatModel.KeyState, isBusy: Bool) -> HUDStateChip {
        if isBusy { return HUDStateChip("WORKING", state: .caution) }
        switch keyState {
        case .present, .unknown: return HUDStateChip("READY", state: .normal)
        case .missing: return HUDStateChip("NO KEY", state: .caution)
        case .rejected: return HUDStateChip("KEY REJECTED", state: .warning)
        }
    }

    static func context(model: ClaudeModel, keyState: ChatModel.KeyState) -> String {
        keyState == .present || keyState == .unknown ? "MODEL \(model.rawValue)" : "SRC api.anthropic.com · no request sent"
    }
}

/// The chat panel in the HUD kit. Every colour, font and shape comes from `HUDTheme.current`.
struct ChatView: View {
    @Bindable var model: ChatModel
    var hud: HUDEnvironment
    var close: () -> Void
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        HUDPanel(title: "Claude", stateChip: ChatPanelText.stateChip(keyState: model.keyState, isBusy: model.isBusy),
                 captions: [model.model.displayName.uppercased()],
                 status: HUDStatusLine(context: ChatPanelText.context(model: model.model, keyState: model.keyState),
                                       keyHints: ChatPanelText.keyHints)) {
            VStack(spacing: 0) {
                toolbar
                hairline
                switch model.keyState {
                case .missing, .rejected: keyPrompt
                case .unknown, .present: conversation
                }
            }
        }
        .frame(minWidth: 360, minHeight: 320)
        .hudEnvironment(hud)
    }

    private var hairline: some View {
        Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(height: HUDMetrics.hairline)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(ClaudeModel.allCases) { m in
                    Button(m.displayName) { model.model = m }
                        .buttonStyle(HUDButtonStyle(model.model == m ? .primary : .secondary))
                        .disabled(model.isBusy)
                        .accessibilityAddTraits(model.model == m ? .isSelected : [])
                }
            }
            Spacer()
            Button { model.newChat() } label: { Text("New") }
                .buttonStyle(.hudSecondary)
                .help("New chat")
                .keyboardShortcut("n", modifiers: .command)
            Button { close() } label: { Text("Close") }
                .buttonStyle(.hudSecondary)
                .help("Close")
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .padding(.vertical, 6)
    }

    private var keyPrompt: some View {
        let a11y = rendering.accessibility
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: "key").font(HUDFont.hero).foregroundStyle(HUDColor.secondaryText(a11y))
                .accessibilityHidden(true)
            Text(model.keyState == .rejected ? "The API key was rejected" : "Add API key")
                .font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
            Text("Claude needs an Anthropic API key. It is stored only in your login Keychain. Nothing is sent until a key is saved.")
                .font(HUDFont.prose)
                .multilineTextAlignment(.center)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .frame(maxWidth: 320)
            HStack {
                SecureField("sk-ant-…", text: $model.keyEntry)
                    .textFieldStyle(.plain)
                    .font(HUDFont.body)
                    .foregroundStyle(HUDColor.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                        .strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                    .onSubmit { model.saveKey() }
                Button("Save") { model.saveKey() }
                    .buttonStyle(.hudPrimary)
                    .disabled(model.keyEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 340)
            if let error = model.keyError {
                Text(error).font(HUDFont.micro).foregroundStyle(HUDColor.warning)
            }
            Button("Open Settings…") { model.openSettings() }.buttonStyle(.hudSecondary)
            Spacer()
        }
        .padding()
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.entries.isEmpty {
                            Text("Ask anything, or ask Claude to open an app, find a file, make a note, or tell you about this Mac.")
                                .font(HUDFont.prose)
                                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                                .padding(.top, 24)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(model.entries) { entry in
                            EntryView(entry: entry).id(entry.id)
                        }
                        if model.isBusy, model.entries.last?.role != .assistant {
                            ProgressView().controlSize(.small).padding(.leading, 4)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(HUDMetrics.cardPadding)
                }
                .onChange(of: model.entries) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if model.pending != .none {
                HStack {
                    if model.pending == .continueCutOff { Button("Continue") { model.continueResponse() }.buttonStyle(.hudSecondary) }
                    if model.pending == .retry { Button("Retry") { model.retry() }.buttonStyle(.hudSecondary) }
                    Spacer()
                }
                .padding(.horizontal, HUDMetrics.cardPadding)
                .padding(.bottom, 6)
            }
            hairline
            composer
        }
    }

    private var composer: some View {
        let a11y = rendering.accessibility
        return VStack(alignment: .leading, spacing: 6) {
            if model.showsSelectionChip {
                // 2.5: shown for 5 s after ⌃⌥A opened chat without a readable selection.
                Button { model.useSelection() } label: { Label("Use selected text", systemImage: "text.cursor") }
                    .buttonStyle(.hudSecondary)
                    .transition(.opacity)
                    .accessibilityHint("Reads the text selected in the app you were using and offers actions on it.")
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message Claude", text: $model.input, axis: .vertical)
                    .textFieldStyle(.hud)
                    .lineLimit(1...6)
                    .onSubmit { model.send() }
                    .disabled(model.isBusy)
                if model.isBusy {
                    Button { model.stop() } label: { Text("Stop") }
                        .buttonStyle(.hudSecondary)
                        .help("Stop")
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button { model.send() } label: { Text("Send") }
                        .buttonStyle(.hudPrimary)
                        .disabled(!model.canSend)
                        .help("Send")
                }
            }
            Toggle("Include screenshot", isOn: $model.includeScreenshot)
                .toggleStyle(.hud)
                .font(HUDFont.micro)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .disabled(!model.screenRecordingGranted || model.isBusy)
                .help(model.screenRecordingGranted
                      ? "Send a screenshot of the display under the mouse with this message."
                      : "Needs Screen Recording permission (System Settings > Privacy & Security).")
            if !model.screenRecordingGranted {
                Text("Screenshots need Screen Recording permission.")
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            }
        }
        .padding(HUDMetrics.cardPadding)
        .animation(HUDMotion.resolved(.fade, for: a11y), value: model.showsSelectionChip)
    }
}

private struct EntryView: View {
    let entry: ChatModel.Entry
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.hasImage {
                        Label("Screenshot attached", systemImage: "photo")
                            .font(HUDFont.micro).foregroundStyle(HUDColor.secondaryText(a11y))
                    }
                    Text(entry.text).textSelection(.enabled)
                        .font(HUDFont.prose)
                        .foregroundStyle(HUDColor.textPrimary)
                        .padding(8)
                        .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                            .strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                }
            }
        case .assistant:
            Text(entry.text).textSelection(.enabled)
                .font(HUDFont.prose)
                .foregroundStyle(HUDColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            Label(entry.text, systemImage: entry.isError ? "xmark.circle" : "wrench.and.screwdriver")
                .font(HUDFont.micro)
                .foregroundStyle(entry.isError ? HUDColor.warning : HUDColor.secondaryText(a11y))
        case .notice:
            Text(entry.text)
                .font(HUDFont.micro)
                .foregroundStyle(entry.isError ? HUDColor.warning : HUDColor.secondaryText(a11y))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
