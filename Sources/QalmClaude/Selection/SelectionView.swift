import QalmCore
import SwiftUI

/// What the popover's header and footer say; kept out of the view so tests can read it.
enum SelectionPanelText {
    static func stateChip(phase: SelectionModel.Phase) -> HUDStateChip {
        switch phase {
        case .choosing: return HUDStateChip("READY", state: .normal)
        case .unavailable: return HUDStateChip("NO TEXT", state: .caution)
        case .streaming: return HUDStateChip("WORKING", state: .caution)
        case .done: return HUDStateChip("DONE", state: .normal)
        case .failed: return HUDStateChip("FAILED", state: .warning)
        }
    }

    static func context(characters: Int?) -> String {
        characters.map { "SEL \($0) ch · sent only when you pick an action" } ?? "SEL none"
    }
}

/// The selection popover in the HUD kit. Every colour, font and shape comes from `HUDTheme.current`.
struct SelectionView: View {
    @Bindable var model: SelectionModel
    var hud: HUDEnvironment
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        HUDPanel(title: "Claude", stateChip: SelectionPanelText.stateChip(phase: model.phase),
                 status: HUDStatusLine(context: SelectionPanelText.context(characters: model.selection?.text.count),
                                       keyHints: [HUDKeyHint(keys: ["Esc"], action: "CLOSE")])) {
            VStack(alignment: .leading, spacing: 10) {
                switch model.phase {
                case .unavailable(let message):
                    Text(message).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.offerClipboard {
                        Button("Use Clipboard Text Instead") { model.useClipboard() }.buttonStyle(.hudSecondary)
                    }
                default:
                    if !model.hasKey {
                        Text("Add an Anthropic API key in Settings to use Claude.")
                            .font(HUDFont.micro).foregroundStyle(HUDColor.caution)
                    }
                    Text(model.preview).font(HUDFont.micro).foregroundStyle(HUDColor.secondaryText(a11y)).lineLimit(2)
                    actions
                    if model.phase != .choosing { resultView }
                }
            }
            .padding(HUDMetrics.cardPadding)
        }
        .frame(width: 420)
        .frame(minHeight: 150)
        .hudEnvironment(hud)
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
            .buttonStyle(.hudSecondary)
            .disabled(!model.hasKey || model.phase == .streaming)
            if model.isAsking {
                HStack {
                    TextField("Ask about the selection", text: $model.askText)
                        .textFieldStyle(.hud)
                        .onSubmit { model.run(.ask(model.askText)) }
                    Button("Ask") { model.run(.ask(model.askText)) }
                        .buttonStyle(.hudPrimary)
                        .disabled(model.askText.trimmingCharacters(in: .whitespaces).isEmpty || model.phase == .streaming)
                }
            }
        }
    }

    @ViewBuilder private var resultView: some View {
        Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(height: HUDMetrics.hairline)
        ScrollView {
            Text(model.result.isEmpty && model.phase == .streaming ? "…" : model.result)
                .font(HUDFont.prose)
                .foregroundStyle(HUDColor.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 60, maxHeight: 260)
        if case .failed(let message) = model.phase {
            Text(message).foregroundStyle(HUDColor.warning).font(HUDFont.micro)
        }
        HStack {
            if let status = model.status {
                Text(status).font(HUDFont.micro).foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            }
            Spacer()
            if model.phase == .streaming {
                Button("Stop") { model.stop() }.buttonStyle(.hudSecondary)
            } else {
                Button("Copy") { model.copy() }.buttonStyle(.hudSecondary).disabled(model.result.isEmpty)
                Button("Replace") { model.replace() }.buttonStyle(.hudPrimary).disabled(model.result.isEmpty)
            }
        }
    }
}
