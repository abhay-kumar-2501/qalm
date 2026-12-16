import AppKit
import QalmCore

/// The slice of `NSPasteboard` the clipboard feature uses, so tests can substitute a fake.
@MainActor protocol PasteboardAccess: AnyObject {
    var changeCount: Int { get }
    var types: [String] { get }
    func data(for type: String) -> Data?
    func string() -> String?
    func fileURLs() -> [URL]
    /// Replaces the pasteboard contents and returns the change count after the write.
    func write(_ content: PasteContent) -> Int
}

enum PasteboardTypes {
    static let fileURL = "public.file-url"
    static let png = "public.png"
    static let tiff = "public.tiff"
    static let jpeg = "public.jpeg"
    static let heic = "public.heic"
    static let rtf = "public.rtf"
    static let string = "public.utf8-plain-text"
}

@MainActor final class SystemPasteboard: PasteboardAccess {
    private let pasteboard: NSPasteboard

    init(_ pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    var changeCount: Int { pasteboard.changeCount }

    var types: [String] { (pasteboard.types ?? []).map(\.rawValue) }

    func data(for type: String) -> Data? { pasteboard.data(forType: NSPasteboard.PasteboardType(type)) }

    func string() -> String? { pasteboard.string(forType: .string) }

    func fileURLs() -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }

    /// Writes one pasteboard item carrying every representation, so the receiving app picks the
    /// richest type it understands (HTML or RTF in a document, the string in a terminal). Files
    /// are one item per file. Local to this Mac: an old history item is not sent to the user's
    /// other devices through Universal Clipboard.
    func write(_ content: PasteContent) -> Int {
        LocalPasteboard.write(items: Self.items(for: content), to: pasteboard, options: .userCopy)
    }

    static func items(for content: PasteContent) -> [NSPasteboardItem] {
        if case .files(let urls) = content.primary {
            return urls.map { url in
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                return item
            }
        }
        guard let representations = content.representations else { return [] }
        let item = NSPasteboardItem()
        for representation in representations {
            item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
        }
        return [item]
    }
}
