import QalmCore
import SwiftUI

/// "The reply was cut off." + Continue, the error + Retry (spec 3.5), or "This chat is too
/// long" + New chat.
struct PendingBar: View {
    let model: ChatModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.pending == .continueCutOff ? "scissors" : "exclamationmark.triangle")
                .foregroundStyle(model.pending == .continueCutOff ? Color.secondary : Color.orange)
                .accessibilityHidden(true)
            Text(ChatPanelText.pendingMessage(model))
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            if model.pending == .continueCutOff {
                Button("Continue") { model.continueResponse() }.buttonStyle(.bordered)
            } else if model.pending == .startNewChat {
                Button("New chat") { model.newChat() }.buttonStyle(.bordered)
            } else {
                Button("Retry") { model.retry() }.buttonStyle(.bordered)
            }
        }
        .nativeCard(padding: 10)
        .accessibilityElement(children: .contain)
    }
}

/// The composer (spec 3.5): chips, a 1 to 8 line field, the plus menu, send / stop, hint line.
struct ComposerView: View {
    @Bindable var model: ChatModel
    @FocusState private var focused: Bool
    /// The caret or selection in the field, so ⇧↩ inserts the newline where the caret is.
    @State private var selection: TextSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                if model.includeScreenshot || model.showsSelectionChip { chips }
                HStack(alignment: .bottom, spacing: 8) {
                    plusMenu
                    TextField("Message Claude", text: $model.input, selection: $selection, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .lineLimit(1...8)
                        .focused($focused)
                        // The rounded field draws its own focus ring (accent stroke below).
                        .focusEffectDisabled()
                        .onSubmit { model.send() }
                        .onKeyPress(.return, phases: .down) { press in
                            // ⇧↩ and ⌥↩ insert a newline; plain ↩ sends (onSubmit).
                            guard press.modifiers.contains(.shift) || press.modifiers.contains(.option) else { return .ignored }
                            let edit = ComposerEditing.insertingNewline(into: model.input, at: selection)
                            model.input = edit.text
                            selection = edit.selection
                            return .handled
                        }
                        .padding(.vertical, 5)
                        .accessibilityLabel("Message")
                    sendButton
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor),
                                  lineWidth: focused ? 2 : 1)
            )
            hintLine
        }
        .padding(12)
        .animation(reduceMotion ? nil : .default, value: model.showsSelectionChip)
        .onAppear { focused = true }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            if model.includeScreenshot {
                HStack(spacing: 4) {
                    Label("Screenshot", systemImage: "camera.viewfinder")
                    Button { model.includeScreenshot = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove screenshot")
                }
                .font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            }
            if model.showsSelectionChip {
                // 2.5: shown for 5 s after ⌃⌥A opened chat without a readable selection.
                Button { model.useSelection() } label: { Label("Use selected text", systemImage: "text.cursor") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .transition(.opacity)
                    .accessibilityHint("Reads the text selected in the app you were using and offers actions on it.")
            }
        }
    }

    private var plusMenu: some View {
        Menu {
            Toggle("Include a screenshot of this display", isOn: $model.includeScreenshot)
                .disabled(!model.screenRecordingGranted)
            if !model.screenRecordingGranted {
                Text("Screenshots need Screen Recording permission (System Settings › Privacy & Security).")
            }
            Button("Use selected text") { model.useSelection() }
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.bottom, 6)
        .help("Add context")
        .accessibilityLabel("Add context")
    }

    @ViewBuilder private var sendButton: some View {
        if model.isBusy {
            Button { model.stop() } label: {
                Image(systemName: "stop.fill").frame(width: 14, height: 14)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop (⌘.)")
            .accessibilityLabel("Stop")
        } else {
            Button { model.send() } label: {
                Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 14, height: 14)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .disabled(!model.canSend)
            .help("Send (↩)")
            .accessibilityLabel("Send")
        }
    }

    private var hintLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(ChatPanelText.hints)
                Spacer(minLength: 8)
                Text(ChatPanelText.privacyHint)
            }
            HStack {
                Text(ChatPanelText.hints)
                Spacer(minLength: 0)
            }
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
        .padding(.horizontal, 6)
    }
}

/// Composer text edits, kept out of the view so tests can check them.
enum ComposerEditing {
    /// Replaces the selection (or inserts at the caret) with a newline and puts the caret after
    /// it. With no known caret the newline goes at the end.
    static func insertingNewline(into text: String, at selection: TextSelection?) -> (text: String, selection: TextSelection) {
        var range = text.endIndex..<text.endIndex
        if let selection, case .selection(let selected) = selection.indices,
           selected.lowerBound >= text.startIndex, selected.upperBound <= text.endIndex,
           text.indices.contains(selected.lowerBound) || selected.lowerBound == text.endIndex {
            range = selected
        }
        let offset = text.distance(from: text.startIndex, to: range.lowerBound)
        var result = text
        result.replaceSubrange(range, with: "\n")
        let caret = result.index(result.startIndex, offsetBy: offset + 1)
        return (result, TextSelection(insertionPoint: caret))
    }
}
