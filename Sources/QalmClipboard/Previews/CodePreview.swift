import AppKit
import QalmCore
import SwiftUI

/// Code (design spec 6.2): `CodeTint` colours, line numbers in tertiary, no soft wrap,
/// horizontal scroll, language tag top-right. JSON is pretty-printed for display only.
struct CodePreview: View {
    let code: String
    let language: String?
    /// Display text, line count and tint from the detail loader; computed here only for the
    /// short preview shown before the payload loads.
    var prepared: PreparedCode? = nil

    /// The text drawn: pretty JSON when it parses, capped at `CodeTint.maxLines` lines. Pure.
    nonisolated static func displayText(_ code: String, language: String?) -> String {
        var text = code
        if language == "json", let pretty = ClipboardActions.json(code, pretty: true) { text = pretty }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > CodeTint.maxLines { text = lines.prefix(CodeTint.maxLines).joined(separator: "\n") }
        return text
    }

    /// Everything drawing needs, in one pass. Pure and thread-safe.
    nonisolated static func prepare(_ code: String, language: String?) -> PreparedCode {
        let text = displayText(code, language: language)
        let lineCount = text.utf8.reduce(into: 1) { if $1 == 10 { $0 += 1 } }
        return PreparedCode(text: text, lineCount: lineCount,
                            tinted: CodeTint.isTintable(text) ? CodeTint.attributed(text, language: language) : nil)
    }

    var body: some View {
        let ready = prepared ?? Self.prepare(code, language: language)
        let text = ready.text
        let lineCount = ready.lineCount
        PreviewScroll(axes: [.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 12) {
                Text((1...max(lineCount, 1)).map(String.init).joined(separator: "\n"))
                    .font(NativeType.code)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.trailing)
                    .accessibilityHidden(true)
                Group {
                    if let tinted = ready.tinted {
                        Text(tinted)
                    } else {
                        Text(text).font(NativeType.code)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
            }
            .padding(.top, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topTrailing) {
            if let language, language != "code" {
                Text(ClipboardPanelText.languageName(language))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.quaternary.opacity(0.6)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code\(language.map { ", \(ClipboardPanelText.languageName($0))" } ?? ""), \(lineCount) lines")
        .accessibilityValue(String(text.prefix(500)))
    }
}
