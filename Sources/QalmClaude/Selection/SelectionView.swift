import QalmCore
import SwiftUI

/// What the popover's header and footer say; kept out of the view so tests can read it.
enum SelectionPanelText {
    static func badge(phase: SelectionModel.Phase) -> PanelBadge {
        switch phase {
        case .choosing: return PanelBadge("Ready", state: .normal)
        case .unavailable: return PanelBadge("No text", state: .caution)
        case .streaming: return PanelBadge("Working", state: .caution)
        case .done: return PanelBadge("Done", state: .normal)
        case .failed: return PanelBadge("Failed", state: .warning)
        }
    }

    static func context(characters: Int?) -> String {
        characters.map { "\($0) characters selected · sent only when you pick an action" } ?? "No selection"
    }
}

/// The selection popover: system fonts and controls on the window's Liquid Glass.
struct SelectionView: View {
    @Bindable var model: SelectionModel

    var body: some View {
        NativePanel(title: "Claude", badge: SelectionPanelText.badge(phase: model.phase),
                    footer: PanelFooter(context: SelectionPanelText.context(characters: model.selection?.text.count),
                                        keyHints: [KeyHint(keys: ["Esc"], action: "Close")])) {
            VStack(alignment: .leading, spacing: 10) {
                switch model.phase {
                case .unavailable(let message):
                    Text(message).font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.offerClipboard {
                        Button("Use Clipboard Text Instead") { model.useClipboard() }.buttonStyle(.bordered)
                    }
                default:
                    if !model.hasKey {
                        Text("Add an Anthropic API key in Settings to use Claude.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text(model.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    actions
                    if model.phase != .choosing { resultView }
                }
            }
            .padding(NativeMetrics.padding)
        }
        .frame(width: 420)
        .frame(minHeight: 150)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(SelectionAction.quickActions, id: \.title) { action in
                    Button(action.title) { model.run(action) }
                }
                Button("Ask…") { model.isAsking = true }
                Spacer(minLength: 0)
                Button("Open in chat") { model.moveToChat() }
                    .help("Move the selection into the chat panel as a quoted block.")
            }
            .buttonStyle(.bordered)
            .disabled(!model.hasKey || model.phase == .streaming)
            if model.isAsking {
                HStack {
                    TextField("Ask about the selection", text: $model.askText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.run(.ask(model.askText)) }
                    Button("Ask") { model.run(.ask(model.askText)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.askText.trimmingCharacters(in: .whitespaces).isEmpty || model.phase == .streaming)
                }
            }
        }
    }

    @ViewBuilder private var resultView: some View {
        Divider()
        ScrollView {
            Text(model.result.isEmpty && model.phase == .streaming ? "…" : model.result)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 60, maxHeight: 260)
        if case .failed(let message) = model.phase {
            Text(message).foregroundStyle(.red).font(.caption)
        }
        HStack {
            if let status = model.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.phase == .streaming {
                Button("Stop") { model.stop() }.buttonStyle(.bordered)
            } else {
                Button("Copy") { model.copy() }.buttonStyle(.bordered).disabled(model.result.isEmpty)
                Button("Replace") { model.replace() }.buttonStyle(.borderedProminent).disabled(model.result.isEmpty)
            }
        }
    }
}
