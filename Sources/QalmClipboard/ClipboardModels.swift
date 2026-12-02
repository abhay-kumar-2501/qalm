import Foundation

/// One history entry. Only previews live in memory; the payload sits in a blob file.
struct ClipboardItem: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, richText, image, files }

    let id: UUID
    var kind: Kind
    var date: Date
    /// At most `ClipboardLimits.previewLength` characters.
    var preview: String
    /// "1200×800", "3 files" and similar.
    var detail: String?
    var sourceName: String?
    var sourceBundleID: String?
    var hash: String
    var blob: String
    /// Plain-text companion of a rich-text item.
    var plainBlob: String?
    var byteSize: Int
    var isPinned: Bool

    // Added with the type-aware history (design spec 6.2). All optional: an `index.json`
    // written before has none of these keys and decodes them as nil, so no migration.
    /// Set by `ClipboardClassifier` on add, or lazily on first display for older items.
    var flavor: ClipboardFlavor?
    /// Code language from `CodeTint.guessLanguage` ("swift", "json"…).
    var language: String?
    var pixelWidth: Int?
    var pixelHeight: Int?
    /// Times the item was pasted or copied back from the panel.
    var useCount: Int?
    /// When the content was first copied (`date` moves on every reuse).
    var firstCopied: Date?
}

enum ClipboardLimits {
    static let previewLength = 200
    static let maxTextBytes = 1_000_000
    static let maxImageBytes = 10_000_000
    static let maxUnpinned = 500
    static let maxPinned = 100
    static let maxTotalBytes = 200 * 1024 * 1024
}

/// How long unpinned history is kept (setting `clipboard.maxAgeDays`).
enum ClipboardRetention {
    /// Default for `clipboard.maxAgeDays`.
    static let defaultDays = 7
    /// The Settings choices, in days; 0 stands for "Forever" (the count and size caps still apply).
    static let choices = [1, 7, 30, 90, 0]

    /// The stored setting (0 = forever) as a store limit.
    static func maxAge(days: Int) -> TimeInterval? {
        days > 0 ? TimeInterval(days) * 86_400 : nil
    }

    static func title(days: Int) -> String {
        switch days {
        case 0: "Forever"
        case 1: "1 day"
        default: "\(days) days"
        }
    }
}

struct SourceApp: Equatable, Sendable {
    var bundleID: String?
    var name: String?
}

/// What the monitor read from the pasteboard, ready for the store.
struct CapturedContent: Equatable, Sendable {
    var kind: ClipboardItem.Kind
    /// Text bytes, RTF bytes, PNG bytes, or newline-separated file URLs.
    var data: Data
    /// Plain string of a rich-text item.
    var plain: String?
    var preview: String
    var detail: String?
}

/// What gets written back to the pasteboard when the user picks an item.
enum PasteContent: Equatable, Sendable {
    case text(String)
    case rich(rtf: Data, plain: String)
    case image(png: Data)
    case files([URL])
}

extension String {
    /// Collapses whitespace runs and trims to the preview length.
    var clipboardPreview: String {
        var out = ""
        var lastWasSpace = false
        for ch in self {
            if out.count >= ClipboardLimits.previewLength { break }
            if ch.isWhitespace || ch.isNewline {
                if !lastWasSpace && !out.isEmpty { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(ch)
                lastWasSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
