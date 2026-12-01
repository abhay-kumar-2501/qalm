import AvionicsCore
import SwiftUI

struct ChatView: View {
    @Bindable var model: ChatModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch model.keyState {
            case .missing, .rejected: keyPrompt
            case .unknown, .present: conversation
            }
        }
        .frame(minWidth: 360, minHeight: 320)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle").foregroundStyle(.secondary)
            Text("Claude").font(.headline)
            Spacer()
            Picker("Model", selection: $model.model) {
                ForEach(ClaudeModel.allCases) { m in Text(m.displayName).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
            .disabled(model.isBusy)
            Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless)
                .help("New chat")
                .keyboardShortcut("n", modifiers: .command)
            Button { close() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var keyPrompt: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "key").font(.largeTitle).foregroundStyle(.secondary)
            Text(model.keyState == .rejected ? "The API key was rejected" : "Add API key").font(.title3)
            Text("Claude needs an Anthropic API key. It is stored only in your login Keychain. Nothing is sent until a key is saved.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 320)
            HStack {
                SecureField("sk-ant-…", text: $model.keyEntry)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.saveKey() }
                Button("Save") { model.saveKey() }
                    .disabled(model.keyEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 340)
            if let error = model.keyError { Text(error).foregroundStyle(.red).font(.caption) }
            Button("Open Settings…") { model.openSettings() }.buttonStyle(.link)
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
                            Text("Ask anything, or ask Claude to open an app, find a file, or make a note.")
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
                    .padding(12)
                }
                .onChange(of: model.entries) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if model.pending != .none {
                HStack {
                    if model.pending == .continueCutOff { Button("Continue") { model.continueResponse() } }
                    if model.pending == .retry { Button("Retry") { model.retry() } }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            Divider()
            composer
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message Claude", text: $model.input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .onSubmit { model.send() }
                    .disabled(model.isBusy)
                if model.isBusy {
                    Button { model.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                        .buttonStyle(.borderless)
                        .help("Stop")
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button { model.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.borderless)
                        .disabled(!model.canSend)
                        .help("Send")
                }
            }
            Toggle("Include screenshot", isOn: $model.includeScreenshot)
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(!model.screenRecordingGranted || model.isBusy)
                .help(model.screenRecordingGranted
                      ? "Send a screenshot of the display under the mouse with this message."
                      : "Needs Screen Recording permission (System Settings > Privacy & Security).")
            if !model.screenRecordingGranted {
                Text("Screenshots need Screen Recording permission.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(12)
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
                        Label("Screenshot attached", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(entry.text).textSelection(.enabled)
                        .padding(8)
                        .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        case .assistant:
            Text(entry.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            Label(entry.text, systemImage: entry.isError ? "xmark.circle" : "wrench.and.screwdriver")
                .font(.caption).foregroundStyle(.secondary)
        case .notice:
            Text(entry.text).font(.callout)
                .foregroundStyle(entry.isError ? Color.red : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
