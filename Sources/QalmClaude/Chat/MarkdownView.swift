import QalmCore
import SwiftUI

/// Attributed strings for inline Markdown and tinted code, cached by their source text so a
/// streaming flush renders only the block that changed (spec 3.4, 3.9).
///
/// Only settled text is stored: the still-streaming tail changes on every 50 ms flush, so caching
/// it would leave one dead entry per flush. The cache is emptied when the chat panel closes.
@MainActor final class MarkdownRenderCache {
    static let shared = MarkdownRenderCache()
    /// Entries kept per cache before it is cleared (a long conversation stays bounded).
    static let capacity = 4_000

    private var inline: [String: AttributedString] = [:]
    private var code: [String: AttributedString] = [:]

    /// Entries currently held (inline + code).
    var count: Int { inline.count + code.count }

    /// Drops every entry (the chat panel closed).
    func removeAll() {
        inline.removeAll()
        code.removeAll()
    }

    /// Inline Markdown (emphasis, links, inline code) with whitespace kept. Inline code gets the
    /// monospaced font on a quaternary run; links take the accent colour. `settled` false (the
    /// streaming tail) renders without storing the result.
    func inline(_ text: String, settled: Bool = true) -> AttributedString {
        if let hit = inline[text] { return hit }
        var value = (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in value.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                value[run.range].font = .system(.body, design: .monospaced)
                value[run.range].backgroundColor = Color.secondary.opacity(0.16)
            }
            if run.link != nil {
                value[run.range].foregroundColor = .accentColor
            }
        }
        guard settled else { return value }
        if inline.count >= Self.capacity { inline.removeAll(keepingCapacity: true) }
        inline[text] = value
        return value
    }

    /// Code with light token tinting for the languages `CodeTint` knows; plain otherwise.
    /// `tint` false (an open block still streaming) skips the scanner and the cache: plain text
    /// is cheap to build and the open block changes on every flush.
    func code(_ text: String, language: String?, tint: Bool) -> AttributedString {
        guard tint else { return AttributedString(text) }
        let key = (language ?? "") + "\u{0}" + text
        if let hit = code[key] { return hit }
        let value = Self.tinted(text, language: CodeTint.language(for: language))
        if code.count >= Self.capacity { code.removeAll(keepingCapacity: true) }
        code[key] = value
        return value
    }

    static func tinted(_ text: String, language: CodeTint.Language?) -> AttributedString {
        guard let language else { return AttributedString(text) }
        var out = AttributedString()
        var cursor = text.startIndex
        for span in CodeTint.spans(in: text, language: language) {
            if cursor < span.range.lowerBound { out += AttributedString(String(text[cursor..<span.range.lowerBound])) }
            var piece = AttributedString(String(text[span.range]))
            switch span.token {
            case .keyword: piece.foregroundColor = .indigo
            case .string: piece.foregroundColor = .teal
            case .comment: piece.foregroundColor = .secondary
            case .number: piece.inlinePresentationIntent = .stronglyEmphasized
            }
            out += piece
            cursor = span.range.upperBound
        }
        if cursor < text.endIndex { out += AttributedString(String(text[cursor...])) }
        return out
    }
}

/// An assistant reply rendered from its Markdown blocks.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    /// Shows the static streaming dot after the last paragraph.
    var streaming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { block in
                MarkdownBlockView(block: block, showsDot: streaming && block.index == blocks.last?.index)
            }
            if streaming, let last = blocks.last, !Self.carriesDot(last) {
                StreamingDot()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func carriesDot(_ block: MarkdownBlock) -> Bool {
        switch block.kind {
        case .paragraph, .heading: return true
        default: return false
        }
    }
}

/// The 6 pt accent dot that follows streaming text. Static: it moves as text grows, never blinks.
struct StreamingDot: View {
    var body: some View {
        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
            .accessibilityLabel("Claude is still writing")
    }

    static var text: Text {
        Text(" ") + Text(Image(systemName: "circle.fill")).font(.system(size: 6)).foregroundColor(.accentColor)
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    var showsDot = false
    private var cache: MarkdownRenderCache { .shared }

    var body: some View {
        switch block.kind {
        case .paragraph:
            inlineText(block.text)
                .font(.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level):
            inlineText(block.text)
                .font(Self.headingFont(level))
                .padding(.top, 6)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
        case .list:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(block.items.enumerated()), id: \.offset) { offset, item in
                    ListItemRow(item: item,
                                text: cache.inline(item.text, settled: !(showsDot && offset == block.items.count - 1)),
                                showsDot: showsDot && offset == block.items.count - 1)
                }
            }
        case .blockquote:
            QuoteBar {
                inlineText(block.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .table:
            if let table = block.table { MarkdownTableView(table: table) }
        case .rule:
            Divider().padding(.vertical, 2)
        case .code(let language, let isOpen):
            CodeBlockView(code: block.text, language: language, isOpen: isOpen)
        }
    }

    private func inlineText(_ text: String) -> Text {
        let base = Text(cache.inline(text, settled: !showsDot))
        return showsDot ? base + StreamingDot.text : base
    }

    static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2.bold()
        case 2: return .title3.bold()
        case 3: return .headline
        default: return .subheadline.bold()
        }
    }
}

/// A 3 pt bar beside quoted content.
struct QuoteBar<Content: View>: View {
    var color: Color = Color.secondary.opacity(0.5)
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ListItemRow: View {
    let item: MarkdownBlock.ListItem
    let text: AttributedString
    var showsDot = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            marker.frame(minWidth: 14, alignment: .trailing)
            (showsDot ? Text(text) + StreamingDot.text : Text(text))
                .font(.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, CGFloat(item.level) * 18)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var marker: some View {
        if let done = item.task {
            Image(systemName: done ? "checkmark.square" : "square")
                .foregroundStyle(done ? Color.accentColor : Color.secondary)
                .accessibilityLabel(done ? "Done" : "Not done")
        } else if item.ordered {
            Text("\(item.number ?? 1).").foregroundStyle(.secondary).monospacedDigit()
        } else {
            Text("•").foregroundStyle(.secondary)
        }
    }
}

struct MarkdownTableView: View {
    let table: MarkdownBlock.Table

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
                        cellText(cell).bold()
                            .gridColumnAlignment(Self.alignment(table.alignments[safe: column]))
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in cellText(cell) }
                    }
                }
            }
            .fixedSize()
        }
        .textSelection(.enabled)
    }

    private func cellText(_ text: String) -> some View {
        Text(MarkdownRenderCache.shared.inline(text)).font(.callout).padding(8)
    }

    static func alignment(_ value: MarkdownBlock.Alignment?) -> HorizontalAlignment {
        switch value ?? .leading {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

private struct ClaudeCopyKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct OpenTelemetryKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    /// Writes text to the clipboard. The chat panel installs a writer that marks qalm's own writes.
    var claudeCopy: @MainActor @Sendable (String) -> Void {
        get { self[ClaudeCopyKey.self] }
        set { self[ClaudeCopyKey.self] = newValue }
    }

    /// Opens the Telemetry dashboard (the chat panel installs the navigator's action).
    var openTelemetry: @MainActor @Sendable () -> Void {
        get { self[OpenTelemetryKey.self] }
        set { self[OpenTelemetryKey.self] = newValue }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// A fenced code block: language and Copy in a 28 pt header, the code in a horizontal scroller.
struct CodeBlockView: View {
    let code: String
    let language: String?
    var isOpen = false
    @State private var copied = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.claudeCopy) private var copyText

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(Self.languageTitle(language)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    copyText(code)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Copy code")
                .accessibilityLabel(copied ? "Copied" : "Copy code")
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(MarkdownRenderCache.shared.code(code, language: language, tint: !isOpen))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(10)
            }
        }
        .nativeCard(padding: 0)
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }
        }
    }

    /// "Swift", "Python", or "Text" when the fence names no language.
    static func languageTitle(_ language: String?) -> String {
        guard let language, !language.isEmpty else { return "Text" }
        switch language {
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "json": return "JSON"
        case "sh", "bash", "zsh": return "Shell"
        default: return language.prefix(1).uppercased() + language.dropFirst()
        }
    }
}
