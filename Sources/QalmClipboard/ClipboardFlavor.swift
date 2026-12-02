import Foundation

/// What a history item is, beyond its pasteboard kind (design spec 6.2). Assigned once by
/// `ClipboardClassifier` and stored in `index.json`.
enum ClipboardFlavor: String, Codable, Sendable, CaseIterable {
    case color, link, email, phone, code, number, path, text, richText, image, files

    /// Unknown raw values (a newer build's flavour) read as plain text rather than failing the
    /// whole index.
    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ClipboardFlavor(rawValue: raw) ?? .text
    }

    /// The flavour an item has before it is classified: from its kind alone.
    static func fallback(for kind: ClipboardItem.Kind) -> ClipboardFlavor {
        switch kind {
        case .text: .text
        case .richText: .richText
        case .image: .image
        case .files: .files
        }
    }

    /// The "Type" row of the metadata grid.
    var title: String {
        switch self {
        case .color: "Colour"
        case .link: "Link"
        case .email: "Email address"
        case .phone: "Phone number"
        case .code: "Code"
        case .number: "Number"
        case .path: "File path"
        case .text: "Text"
        case .richText: "Rich text"
        case .image: "Image"
        case .files: "Files"
        }
    }

    /// Words accepted after `type:` in the search field.
    static func parse(typeWord word: String) -> Set<ClipboardFlavor>? {
        switch word.lowercased() {
        case "text", "txt": [.text, .richText]
        case "rich", "rtf", "richtext": [.richText]
        case "link", "links", "url", "urls": [.link]
        case "image", "images", "img", "picture", "png": [.image]
        case "file", "files": [.files, .path]
        case "path", "paths": [.path]
        case "color", "colors", "colour", "colours": [.color]
        case "code": [.code]
        case "email", "mail": [.email]
        case "phone", "tel": [.phone]
        case "number", "numbers", "num": [.number]
        default: nil
        }
    }
}

/// The type chips in the search zone (design spec 6.1).
enum ClipboardChip: String, CaseIterable, Identifiable, Sendable {
    case all, text, links, images, files, colours, code

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .text: "Text"
        case .links: "Links"
        case .images: "Images"
        case .files: "Files"
        case .colours: "Colours"
        case .code: "Code"
        }
    }

    /// The flavours a chip keeps; nil for All.
    var flavors: Set<ClipboardFlavor>? {
        switch self {
        case .all: nil
        case .text: [.text, .richText, .email, .phone, .number]
        case .links: [.link]
        case .images: [.image]
        case .files: [.files, .path]
        case .colours: [.color]
        case .code: [.code]
        }
    }

    /// Tab moves to the next chip, ⇧Tab to the previous one; both wrap.
    func step(_ delta: Int) -> ClipboardChip {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + delta % all.count + all.count) % all.count]
    }
}

extension ClipboardItem {
    /// The stored flavour, or the kind's fallback until the item is classified.
    var resolvedFlavor: ClipboardFlavor { flavor ?? ClipboardFlavor.fallback(for: kind) }
}
