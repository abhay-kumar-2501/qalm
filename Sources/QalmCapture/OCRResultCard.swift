import AppKit
import NaturalLanguage
import Observation
import QalmCore
import SwiftUI

/// State of the result card under the selection (design spec 7.1). The overlay's key handler
/// drives it; the view only draws.
@MainActor @Observable final class OCRCardModel {
    enum Content: Equatable {
        /// Pass 2 is running.
        case reading
        /// Text as read, with its line breaks.
        case text(String)
        /// Nothing found; "Copy image" is still offered.
        case empty
    }

    var content: Content = .reading
    /// Detected once when the text arrives.
    var language: String?
    var keepLineBreaks = true
    /// One-shot status in the action bar ("Line breaks off").
    var toast: String?
    let actions = ActionPanelModel()

    /// The text as it would be copied with ↩.
    var displayText: String {
        guard case .text(let text) = content else { return "" }
        return keepLineBreaks ? text : OCRText.oneLine(text)
    }

    var hasText: Bool {
        if case .text = content { return true }
        return false
    }

    /// The URL ⌘O opens when the text is one link, email address or phone number.
    var openable: URL? {
        guard case .text(let text) = content else { return nil }
        return OCRCardText.openableURL(in: text)
    }
}

/// Pure text helpers of the card.
enum OCRCardText {
    static let maxVisibleLines = 8

    /// `62 characters · 2 lines · English`.
    static func summary(_ text: String, language: String?) -> String {
        let characters = text.count
        let lines = text.isEmpty ? 0 : text.split(whereSeparator: \.isNewline).count
        var parts = ["\(characters) \(characters == 1 ? "character" : "characters")",
                     "\(lines) \(lines == 1 ? "line" : "lines")"]
        if let language { parts.append(language) }
        return parts.joined(separator: " · ")
    }

    /// The dominant language's name in the user's locale, or nil when unsure or the text is short.
    static func languageName(of text: String, locale: Locale = .current) -> String? {
        guard text.count >= 8 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return locale.localizedString(forLanguageCode: language.rawValue)
    }

    /// When the whole text (trimmed) is one URL, email address or phone number: what to open.
    static func openableURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
                                                  | NSTextCheckingResult.CheckingType.phoneNumber.rawValue) else { return nil }
        let whole = NSRange(trimmed.startIndex..., in: trimmed)
        let matches = detector.matches(in: trimmed, options: [], range: whole)
        guard matches.count == 1, let match = matches.first, match.range == whole else { return nil }
        if match.resultType == .phoneNumber, let number = match.phoneNumber {
            let digits = number.filter { $0.isNumber || $0 == "+" }
            return digits.isEmpty ? nil : URL(string: "tel:\(digits)")
        }
        guard let url = match.url, let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    /// "Open link", "Write email", "Call".
    static func openTitle(for url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "mailto": "Write email"
        case "tel": "Call"
        default: "Open link"
        }
    }

    /// Card frame in view points (origin top-left): under the selection, left-aligned with it,
    /// above when there is no room below, inside the bounds with an 8 pt margin.
    static func placement(selection: CGRect, cardSize: CGSize, bounds: CGRect, gap: CGFloat = 12) -> CGRect {
        let margin: CGFloat = 8
        let x = min(max(selection.minX, bounds.minX + margin), bounds.maxX - margin - cardSize.width)
        var y = selection.maxY + gap
        if y + cardSize.height > bounds.maxY - margin {
            y = selection.minY - gap - cardSize.height
            if y < bounds.minY + margin { y = bounds.maxY - margin - cardSize.height }
        }
        return CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height)
    }
}

/// The 420-wide card: recognised text, a summary line and the action bar.
struct OCRResultCardView: View {
    @Bindable var model: OCRCardModel
    /// False draws a flat material stand-in and plain text instead of a scroll view (offscreen
    /// renders draw neither glass nor AppKit-backed scroll views).
    var usesGlass = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let width: CGFloat = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                content
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(14)
            ActionBar(status: model.toast.map { ActionBarStatus($0) },
                      primary: model.hasText ? "Copy" : "Copy image",
                      hints: model.hasText ? [KeyHint(keys: ["⌥", "↩"], action: "One line"),
                                              KeyHint(keys: ["⌘", "⇧", "C"], action: "Image")] : [],
                      showsActions: model.hasText)
        }
        .frame(width: Self.width, alignment: .leading)
        .frame(minHeight: model.actions.isOpen ? 250 : nil, alignment: .bottom)
        .background { background }
        .overlay(alignment: .bottomTrailing) {
            if model.actions.isOpen {
                ActionPanelView(model: model.actions)
                    .padding(.trailing, 8)
                    .padding(.bottom, NativeKitMetrics.actionBarHeight + 4)
                    .transition(.opacity)
            }
        }
        .nativeAnimation(NativeMotion.fade, value: model.actions.isOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recognised text")
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .reading:
            VStack(alignment: .leading, spacing: 8) {
                OCRReadingBar(reduceMotion: reduceMotion)
                Text("Reading text…")
                    .font(NativeType.code)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Reading text")
        case .empty:
            Text("No text found in the selection")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .text:
            if usesGlass {
                ScrollView {
                    Text(model.displayText)
                        .font(NativeType.code)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: CGFloat(OCRCardText.maxVisibleLines) * 15)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(model.displayText)
            } else {
                Text(model.displayText)
                    .font(NativeType.code)
                    .lineLimit(OCRCardText.maxVisibleLines)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summary: String {
        switch model.content {
        case .reading: return "Selection"
        case .empty: return "Copy the region as an image instead"
        case .text:
            let text = model.displayText
            var line = OCRCardText.summary(text, language: model.language)
            if !model.keepLineBreaks { line += " · joined" }
            return line
        }
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous)
        if usesGlass {
            Color.clear.nativeGlass(cornerRadius: NativeMetrics.panelCornerRadius)
        } else {
            shape.fill(.regularMaterial)
                .overlay(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.78)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

/// A determinate-looking progress line: one ease-out sweep to 90 %, then it waits (no repeat).
struct OCRReadingBar: View {
    var reduceMotion: Bool
    @State private var progress: CGFloat = 0.08

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor).frame(width: proxy.size.width * progress)
                }
        }
        .frame(height: 3)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { progress = 0.9 }
        }
        .accessibilityHidden(true)
    }
}

/// The capsule at the top centre of the frozen frame (replaces `OCRHint`).
struct OCRHintCapsule: View {
    var usesGlass = true

    var body: some View {
        HStack(spacing: 14) {
            Text("Drag over text, or click a line")
                .foregroundStyle(.primary)
            HStack(spacing: 5) {
                Text("Select all").foregroundStyle(.secondary)
                ShortcutText("A")
                Text("·").foregroundStyle(.tertiary)
                Text("Cancel").foregroundStyle(.secondary)
                ShortcutText("esc")
            }
            .font(NativeType.keyHint)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background {
            if usesGlass {
                Color.clear.nativeGlass(cornerRadius: 18)
            } else {
                Capsule().fill(Color.black.opacity(0.55)).overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Drag over text, or click a line. A selects all, Escape cancels.")
    }
}
