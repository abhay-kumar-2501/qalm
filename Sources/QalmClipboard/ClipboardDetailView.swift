import AppKit
import QalmCore
import SwiftUI

/// The detail pane (design spec 6.1): the type-aware preview fills the top, the metadata grid
/// sits under a divider. Content swaps with the `settle` motion.
struct ClipboardDetailView: View {
    @Bindable var model: ClipboardPanelModel

    static let padding: CGFloat = 16
    static let gridRowHeight: CGFloat = 22

    var body: some View {
        if let item = model.selectedItem {
            VStack(spacing: 0) {
                preview(for: item)
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
                    .padding(Self.padding)
                    .id(item.id)
                    .transition(.opacity)
                Divider()
                MetadataGrid(rows: ClipboardPanelText.metadata(for: item, detail: model.detail?.id == item.id ? model.detail : nil,
                                                               now: model.now(), calendar: model.calendar))
                    .padding(.horizontal, Self.padding)
                    .padding(.vertical, 10)
            }
            .nativeAnimation(NativeMotion.settle, value: item.id)
        } else {
            Text("Copy something and it shows up here.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func preview(for item: ClipboardItem) -> some View {
        let detail = model.detail?.id == item.id ? model.detail : nil
        if model.isEditing {
            EditPreview(text: $model.editText)
        } else {
            switch item.resolvedFlavor {
            case .color:
                if let color = ColorParsing.parse(item.preview) {
                    ColorPreview(color: color) { format in model.run(.copyColor(format)) }
                } else {
                    TextPreview(text: item.preview, expanded: true, onShowAll: {})
                }
            case .link:
                if let url = URL(string: item.preview.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    LinkPreview(url: url, info: model.linkInfo[item.preview], linkIconsOn: model.linkIconsEnabled())
                } else {
                    TextPreview(text: item.preview, expanded: true, onShowAll: {})
                }
            case .email, .phone, .number:
                HeroValuePreview(value: detail?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? item.preview,
                                 flavor: item.resolvedFlavor)
            case .code:
                CodePreview(code: detail?.text ?? item.preview, language: item.language, prepared: detail?.code)
            case .path, .files:
                FilesPreview(files: detail?.files ?? [])
            case .text:
                TextPreview(text: detail?.text ?? item.preview, expanded: model.expandedTextID == item.id,
                            onShowAll: { model.expandedTextID = item.id },
                            collapsed: detail.map { (text: $0.visibleText ?? $0.text ?? item.preview, truncated: $0.isTruncated) })
            case .richText:
                RichTextPreview(attributed: detail?.attributed,
                                plain: detail.map { $0.visibleText ?? $0.text ?? item.preview } ?? item.preview,
                                showsPlain: $model.showsPlainRichText)
            case .image:
                ImagePreview(image: detail?.image, pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight)
            }
        }
    }
}

/// Two columns of label–value pairs, rows 22 high.
struct MetadataGrid: View {
    let rows: [(String, String)]

    struct Pair: Identifiable {
        var id: Int
        var first: (String, String)
        var second: (String, String)?
    }

    /// Label–value rows two to a line. Pure.
    static func pairs(_ rows: [(String, String)]) -> [Pair] {
        var result: [Pair] = []
        var index = 0
        while index < rows.count {
            let second: (String, String)? = index + 1 < rows.count ? rows[index + 1] : nil
            result.append(Pair(id: index, first: rows[index], second: second))
            index += 2
        }
        return result
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
            ForEach(Self.pairs(rows)) { pair in
                GridRow {
                    label(pair.first.0)
                    value(pair.first)
                    if let second = pair.second {
                        label(second.0)
                        value(second)
                    }
                }
                .frame(height: ClipboardDetailView.gridRowHeight)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    private func value(_ row: (String, String)) -> some View {
        Text(row.1)
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(row.0): \(row.1)")
    }
}

/// Edit before pasting (⌘E): the text becomes editable; ⌘↩ pastes it, Esc leaves.
struct EditPreview: View {
    @Binding var text: String
    @Environment(\.clipboardOffscreen) private var offscreen
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Editing: ⌘↩ pastes this text without saving it to the history", systemImage: "pencil")
                .font(.caption)
                .foregroundStyle(.secondary)
            Group {
                if offscreen {
                    Text(text)
                        .font(.body)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                } else {
                    TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .padding(4)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
        }
        .onAppear { focused = true }
        .accessibilityLabel("Edit before pasting")
    }
}

/// Email, phone and number values at hero size.
struct HeroValuePreview: View {
    let value: String
    let flavor: ClipboardFlavor

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: flavor == .email ? "envelope" : flavor == .phone ? "phone" : "number")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(value)
                .font(NativeType.hero)
                .lineLimit(2)
                .minimumScaleFactor(0.4)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if flavor == .number {
                ForEach(NumberAlternates.alternates(for: value), id: \.self) { line in
                    Text(line).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The calculator-style alternates of a copied number: grouped, scientific, hex.
enum NumberAlternates {
    static func value(of text: String) -> Double? {
        var cleaned = text.filter { $0.isNumber || $0 == "." || $0 == "-" || $0 == "e" || $0 == "E" || $0 == "+" }
        if cleaned.hasPrefix("+") { cleaned.removeFirst() }
        return Double(cleaned)
    }

    static func alternates(for text: String) -> [String] {
        guard let v = value(of: text) else { return [] }
        var lines: [String] = []
        lines.append(v.formatted(.number.precision(.fractionLength(0...6))))
        if abs(v) >= 1000 || (abs(v) < 0.001 && v != 0) {
            lines.append(v.formatted(.number.notation(.scientific).precision(.significantDigits(1...6))))
        }
        if v == v.rounded(), abs(v) < 1e15 { lines.append("0x" + String(Int64(v), radix: 16, uppercase: true)) }
        return lines
    }
}
