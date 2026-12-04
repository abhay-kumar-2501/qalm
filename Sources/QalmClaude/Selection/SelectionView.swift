import QalmCore
import SwiftUI

/// What the popover says; kept out of the view so tests can read it.
enum SelectionPanelText {
    static let width: CGFloat = 440
    static let minHeight: CGFloat = 196
    static let maxHeight: CGFloat = 460

    /// "1,284 characters · Safari".
    static func caption(characters: Int, appName: String?) -> String {
        let count = "\(characters.formatted()) character\(characters == 1 ? "" : "s")"
        guard let appName, !appName.isEmpty else { return count }
        return "\(count) · \(appName)"
    }

    /// Panel height for a phase: the full height once a result streams or is shown (the result
    /// scrolls inside it), otherwise the content's own height within 196...460.
    static func height(for phase: SelectionModel.Phase, fitting: CGFloat) -> CGFloat {
        if phase == .streaming || phase == .done { return maxHeight }
        return min(max(fitting, minHeight), maxHeight)
    }

    /// The change view as styled text: insertions green and underlined, deletions red and struck
    /// through (colour is never the only cue).
    static func changes(_ ops: [WordDiff.Op]) -> AttributedString {
        var out = AttributedString()
        for (index, op) in ops.enumerated() {
            if index > 0 { out += AttributedString(" ") }
            switch op {
            case .same(let text):
                out += AttributedString(text)
            case .inserted(let text):
                var piece = AttributedString(text)
                piece.foregroundColor = .green
                piece.underlineStyle = .single
                out += piece
            case .deleted(let text):
                var piece = AttributedString(text)
                piece.foregroundColor = .red
                piece.strikethroughStyle = .single
                out += piece
            }
        }
        return out
    }
}

/// The selection popover (spec 3.6) on the window's glass.
struct SelectionView: View {
    @Bindable var model: SelectionModel
    @FocusState private var askFocused: Bool
    @FocusState private var rootFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.phase {
            case .unavailable(let message):
                unavailable(message)
            default:
                preview
                if !model.hasKey {
                    Label("Add an Anthropic API key in Settings to use Claude.", systemImage: "key")
                        .font(.caption).foregroundStyle(.orange)
                }
                quickActions
                askField
                if model.phase != .choosing {
                    Divider()
                    resultArea
                }
            }
        }
        .padding(14)
        .frame(width: SelectionPanelText.width, alignment: .topLeading)
        .frame(minHeight: SelectionPanelText.minHeight - 40, alignment: .top)
        .focusable()
        .focusEffectDisabled()
        .focused($rootFocused)
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard !askFocused, model.phase != .streaming, model.hasKey,
                  let key = press.characters.first, let action = SelectionAction.quickAction(forKey: key) else { return .ignored }
            model.run(action)
            return .handled
        }
        .onAppear { rootFocused = true }
        .environment(\.claudeCopy, { [weak model] text in model?.copy(text: text) })
    }

    private func unavailable(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "text.badge.xmark").font(.system(size: 28)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No selected text").font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.offerClipboard {
                Button("Use clipboard text") { model.useClipboard() }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .overlay(alignment: .topTrailing) { PanelCloseButton() }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 4) {
                QuoteBar(color: .accentColor) {
                    Text(model.preview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                PanelCloseButton()   // like Esc: fade out, focus back to the user's app
            }
            HStack(spacing: 6) {
                Text(SelectionPanelText.caption(characters: model.selection?.text.count ?? 0,
                                                appName: model.selection?.targetApp?.localizedName))
                if model.selection?.source == .clipboard { Text("· Copied from the clipboard") }
            }
            .font(.caption).foregroundStyle(.tertiary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var quickActions: some View {
        HStack(spacing: 6) {
            ForEach(SelectionAction.quickActions, id: \.title) { action in
                Button { model.run(action) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: action.symbol)
                        Text(action.title)
                        if let key = action.keyEquivalent {
                            Text(String(key)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                        }
                    }
                }
                .help("\(action.title) (\(action.keyEquivalent.map(String.init) ?? ""))")
                .accessibilityHint("Key \(action.keyEquivalent.map(String.init) ?? "")")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!model.hasKey || model.phase == .streaming)
    }

    private var askField: some View {
        TextField("Ask about this…", text: $model.askText)
            .textFieldStyle(.roundedBorder)
            .focused($askFocused)
            .onSubmit { model.run(.ask(model.askText)) }
            .disabled(!model.hasKey || model.phase == .streaming)
    }

    @ViewBuilder private var resultArea: some View {
        if case .failed(let message) = model.phase {
            HStack(alignment: .firstTextBaseline) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                Spacer()
                if let action = model.lastAction {
                    Button("Retry") { model.run(action) }.buttonStyle(.bordered)
                }
            }
        } else {
            if model.offersChangeView {
                Toggle("Show changes", isOn: $model.showsChanges)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }
            ScrollView {
                Group {
                    if model.showsChanges, model.offersChangeView, let selection = model.selection {
                        if let ops = WordDiff.diff(selection.text, model.result) {
                            Text(SelectionPanelText.changes(ops)).font(.body).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text("The text is too long to compare.").font(.callout).foregroundStyle(.secondary)
                        }
                    } else if model.result.isEmpty {
                        ThinkingRow()
                    } else {
                        MarkdownView(blocks: MarkdownBlocks.parse(model.result), streaming: model.phase == .streaming)
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: .infinity)
            footer
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if model.phase == .streaming {
                    Button("Stop") { model.stop() }.buttonStyle(.bordered).keyboardShortcut(".", modifiers: .command)
                } else {
                    replaceButton
                    Button("Copy") { model.copy() }.buttonStyle(.bordered).disabled(model.result.isEmpty)
                    Button("Open in chat") { model.moveToChat() }.buttonStyle(.bordered)
                        .help("Move the selection into the chat panel as a quoted block.")
                }
                Spacer(minLength: 6)
                if let caption = model.costCaption {
                    Text(caption).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Estimated from the price table in Settings › Background tasks.")
                }
            }
            .controlSize(.small)
            if let status = model.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var replaceButton: some View {
        if model.lastAction?.offersChangeView == true {
            Button("Replace") { model.replace() }.buttonStyle(.borderedProminent).disabled(!model.canReplace)
        } else {
            Button("Replace") { model.replace() }.buttonStyle(.bordered).disabled(!model.canReplace)
        }
    }
}
