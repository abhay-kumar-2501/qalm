import AppKit
import QalmCore
import SwiftUI

/// Plain text: up to 10 000 characters, then "Show all" (design spec 6.2).
struct TextPreview: View {
    let text: String
    let expanded: Bool
    let onShowAll: () -> Void

    static let limit = 10_000

    /// The part shown before "Show all", and whether more exists. Pure.
    static func visible(_ text: String, expanded: Bool) -> (text: String, truncated: Bool) {
        guard !expanded, text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)), true)
    }

    var body: some View {
        let shown = Self.visible(text, expanded: expanded)
        PreviewScroll {
            VStack(alignment: .leading, spacing: 10) {
                Text(shown.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if shown.truncated {
                    Button("Show all", action: onShowAll)
                        .buttonStyle(.link)
                        .accessibilityHint("Shows the rest of the copied text")
                }
            }
        }
        .accessibilityLabel("Copied text")
    }
}

/// Rich text rendered read-only, with a Rich / Plain switch.
struct RichTextPreview: View {
    let rtf: Data?
    let plain: String
    @Binding var showsPlain: Bool
    @Environment(\.clipboardOffscreen) private var offscreen

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !offscreen {
                Picker("Show as", selection: $showsPlain) {
                    Text("Rich").tag(false)
                    Text("Plain").tag(true)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .fixedSize()
            }
            PreviewScroll {
                Group {
                    if !showsPlain, let attributed = Self.attributed(rtf) {
                        Text(attributed)
                    } else {
                        Text(TextPreview.visible(plain, expanded: false).text)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityLabel("Copied rich text")
    }

    static func attributed(_ rtf: Data?) -> AttributedString? {
        guard let rtf, let ns = NSAttributedString(rtf: rtf, documentAttributes: nil) else { return nil }
        let clipped = ns.length > TextPreview.limit ? ns.attributedSubstring(from: NSRange(location: 0, length: TextPreview.limit)) : ns
        return try? AttributedString(clipped, including: \.appKit)
    }
}

/// A scroll view, or, in offscreen renders (which cannot draw scroll views), the content
/// clipped to the top-leading corner.
struct PreviewScroll<Content: View>: View {
    var axes: Axis.Set = .vertical
    @ViewBuilder var content: Content
    @Environment(\.clipboardOffscreen) private var offscreen

    var body: some View {
        if offscreen {
            content
                .fixedSize(horizontal: axes.contains(.horizontal), vertical: true)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        } else {
            ScrollView(axes) { content }
        }
    }
}
