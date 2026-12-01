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
    static let rtf = "public.rtf"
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

    func write(_ content: PasteContent) -> Int {
        pasteboard.clearContents()
        switch content {
        case .text(let text):
            pasteboard.setString(text, forType: .string)
        case .rich(let rtf, let plain):
            pasteboard.setData(rtf, forType: .rtf)
            pasteboard.setString(plain, forType: .string)
        case .image(let png):
            pasteboard.setData(png, forType: .png)
        case .files(let urls):
            pasteboard.writeObjects(urls as [NSURL])
        }
        return pasteboard.changeCount
    }
}
