import QalmCore
import SwiftUI

/// What the chat header and footer say; kept out of the view so tests can read it.
enum ChatPanelText {
    static let keyHints: [KeyHint] = [
        KeyHint(keys: ["↩"], action: "Send"),
        KeyHint(keys: ["⌘", "N"], action: "New"),
        KeyHint(keys: ["⌘", "."], action: "Stop"),
        KeyHint(keys: ["Esc"], action: "Close"),
    ]

    static func badge(keyState: ChatModel.KeyState, isBusy: Bool) -> PanelBadge {
        if isBusy { return PanelBadge("Working", state: .caution) }
        switch keyState {
        case .present, .unknown: return PanelBadge("Ready", state: .normal)
        case .missing: return PanelBadge("No key", state: .caution)
        case .rejected: return PanelBadge("Key rejected", state: .warning)
        }
    }

    static func context(model: ClaudeModel, keyState: ChatModel.KeyState) -> String {
        keyState == .present || keyState == .unknown ? "Model \(model.rawValue)" : "Source api.anthropic.com · no request sent"
    }
}

/// The chat panel: system fonts and controls on the window's Liquid Glass.
struct ChatView: View {
    @Bindable var model: ChatModel
    var close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NativePanel(title: "Claude", badge: ChatPanelText.badge(keyState: model.keyState, isBusy: model.isBusy),
                    captions: [model.model.displayName],
                    footer: PanelFooter(context: ChatPanelText.context(model: model.model, keyState: model.keyState),
                                        keyHints: ChatPanelText.keyHints)) {
            VStack(spacing: 0) {
                toolbar
                Divider()
                switch model.keyState {
                case .missing, .rejected: keyPrompt
                case .unknown, .present: conversation
                }
            }
        }
        .frame(minWidth: 360, minHeight: 320)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Model", selection: $model.model) {
                ForEach(ClaudeModel.chatModels) { m in Text(m.displayName).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(model.isBusy)
            Spacer()
            Button { model.newChat() } label: { Text("New") }
                .buttonStyle(.bordered)
                .help("New chat")
                .keyboardShortcut("n", modifiers: .command)
            Button { close() } label: { Text("Close") }
                .buttonStyle(.bordered)
                .help("Close")
        }
        .padding(.horizontal, NativeMetrics.padding)
        .padding(.vertical, 6)
    }

    private var keyPrompt: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "key").font(.largeTitle).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(model.keyState == .rejected ? "The API key was rejected" : "Add API key")
                .font(.headline)
            Text("Claude needs an Anthropic API key. It is stored only in your login Keychain. Nothing is sent until a key is saved.")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 320)
            HStack {
                SecureField("sk-ant-…", text: $model.keyEntry)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.saveKey() }
                Button("Save") { model.saveKey() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.keyEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 340)
            if let error = model.keyError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Button("Open Settings…") { model.openSettings() }.buttonStyle(.bordered)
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
                                .font(.body)
                                .foregroundStyle(.secondary)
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
                    .padding(NativeMetrics.padding)
                }
                .onChange(of: model.entries) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if model.pending != .none {
                HStack {
                    if model.pending == .continueCutOff { Button("Continue") { model.continueResponse() }.buttonStyle(.bordered) }
                    if model.pending == .retry { Button("Retry") { model.retry() }.buttonStyle(.bordered) }
                    Spacer()
                }
                .padding(.horizontal, NativeMetrics.padding)
                .padding(.bottom, 6)
            }
            Divider()
            composer
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.showsSelectionChip {
                // 2.5: shown for 5 s after ⌃⌥A opened chat without a readable selection.
                Button { model.useSelection() } label: { Label("Use selected text", systemImage: "text.cursor") }
                    .buttonStyle(.bordered)
                    .transition(.opacity)
                    .accessibilityHint("Reads the text selected in the app you were using and offers actions on it.")
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message Claude", text: $model.input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .onSubmit { model.send() }
                    .disabled(model.isBusy)
                if model.isBusy {
                    Button { model.stop() } label: { Text("Stop") }
                        .buttonStyle(.bordered)
                        .help("Stop")
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button { model.send() } label: { Text("Send") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canSend)
                        .help("Send")
                }
            }
            Toggle("Include screenshot", isOn: $model.includeScreenshot)
                .toggleStyle(.checkbox)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(!model.screenRecordingGranted || model.isBusy)
                .help(model.screenRecordingGranted
                      ? "Send a screenshot of the display under the mouse with this message."
                      : "Needs Screen Recording permission (System Settings > Privacy & Security).")
            if !model.screenRecordingGranted {
                Text("Screenshots need Screen Recording permission.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(NativeMetrics.padding)
        .animation(reduceMotion ? nil : .default, value: model.showsSelectionChip)
    }
}

private struct EntryView: View {
    let entry: ChatModel.Entry

    var body: some View {
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.hasImage {
                        Label("Screenshot attached", systemImage: "photo")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(entry.text).textSelection(.enabled)
                        .font(.body)
                        .padding(8)
                        .background(.quaternary.opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                }
            }
        case .assistant:
            Text(entry.text).textSelection(.enabled)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            Label(entry.text, systemImage: entry.isError ? "xmark.circle" : "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(entry.isError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
        case .notice:
            Text(entry.text)
                .font(.caption)
                .foregroundStyle(entry.isError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
