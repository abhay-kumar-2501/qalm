import AppKit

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
    /// richest type it understands (HTML or RTF in a document, the string in a terminal).
    func write(_ content: PasteContent) -> Int {
        pasteboard.clearContents()
        if case .files(let urls) = content.primary {
            pasteboard.writeObjects(urls as [NSURL])
        } else if let representations = content.representations {
            let item = NSPasteboardItem()
            for representation in representations {
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            pasteboard.writeObjects([item])
        }
        return pasteboard.changeCount
    }
}
