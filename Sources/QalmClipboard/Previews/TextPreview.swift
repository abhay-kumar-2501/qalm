import AppKit
import QalmCore
import SwiftUI

/// Plain text: up to 10 000 characters, then "Show all" (design spec 6.2).
struct TextPreview: View {
    let text: String
    let expanded: Bool
    let onShowAll: () -> Void
    /// `visible(text, expanded: false)` computed by the detail loader, so a long text is not
    /// measured on every render.
    var collapsed: (text: String, truncated: Bool)? = nil

    nonisolated static let limit = 10_000

    /// The part shown before "Show all", and whether more exists. Pure.
    nonisolated static func visible(_ text: String, expanded: Bool) -> (text: String, truncated: Bool) {
        guard !expanded, text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)), true)
    }

    @Environment(\.clipboardOffscreen) private var offscreen

    var body: some View {
        // Expanded text can be a megabyte. A SwiftUI `Text` lays all of it out at once and freezes;
        // a read-only AppKit text view lays out only what is on screen.
        if expanded && !offscreen {
            FullTextView(text: text)
                .accessibilityLabel("Copied text")
        } else {
            collapsedBody
        }
    }

    private var collapsedBody: some View {
        let shown = expanded ? (text: text, truncated: false) : (collapsed ?? Self.visible(text, expanded: false))
        return PreviewScroll {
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

/// The whole copied text in a read-only, selectable `NSTextView` inside a scroll view. It looks
/// like the `Text` it replaces: body font, primary label color (light and dark), no padding of
/// its own (the preview pane supplies it), transparent background.
struct FullTextView: NSViewRepresentable {
    let text: String

    final class Coordinator {
        var shown: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        if let textView = scroll.documentView as? NSTextView {
            Self.configure(textView)
            textView.string = text
            context.coordinator.shown = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, context.coordinator.shown != text else { return }
        textView.string = text
        context.coordinator.shown = text
    }

    /// The look and the read-only behavior, in one place (tests check it).
    static func configure(_ textView: NSTextView) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.font = NSFont.preferredFont(forTextStyle: .body)
        textView.textColor = .labelColor
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.setAccessibilityLabel("Copied text")
    }
}

/// Rich text rendered read-only, with a Rich / Plain switch. The RTF is parsed by the detail
/// loader off the main actor (`attributed(_:)`), never while drawing.
struct RichTextPreview: View {
    let attributed: AttributedString?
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
                    if !showsPlain, let attributed {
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

    nonisolated static func attributed(_ rtf: Data?) -> AttributedString? {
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
