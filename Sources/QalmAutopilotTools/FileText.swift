import AppKit
import Foundation
import PDFKit

/// Reads the text of a file for `files_read_text` (10A.3): the first 200 KB; PDFs through PDFKit
/// with the metadata title; `.docx`, `.rtf` and friends through `NSAttributedString`.
enum FileTextReader {
    static let byteLimit = 200 * 1024

    struct Extract: Equatable {
        var title: String?
        var text: String
        var truncated: Bool
        var kind: String
    }

    enum ReadError: Error, Equatable { case notAFile, unreadable, binary }

    static func read(_ url: URL) throws -> Extract {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ReadError.notAFile
        }
        switch url.pathExtension.lowercased() {
        case "pdf": return try readPDF(url)
        case "docx": return try readRich(url, type: .officeOpenXML, kind: "docx")
        case "doc": return try readRich(url, type: .docFormat, kind: "doc")
        case "rtf": return try readRich(url, type: .rtf, kind: "rtf")
        case "rtfd": return try readRich(url, type: .rtfd, kind: "rtfd")
        case "odt": return try readRich(url, type: .openDocument, kind: "odt")
        default: return try readPlain(url)
        }
    }

    private static func readPDF(_ url: URL) throws -> Extract {
        guard let document = PDFDocument(url: url) else { throw ReadError.unreadable }
        let title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var text = ""
        var truncated = false
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let pageText = page.string else { continue }
            text += pageText + "\n"
            if text.utf8.count > byteLimit { truncated = true; break }
        }
        return clip(Extract(title: (title?.isEmpty ?? true) ? nil : title, text: text, truncated: truncated, kind: "pdf"))
    }

    private static func readRich(_ url: URL, type: NSAttributedString.DocumentType, kind: String) throws -> Extract {
        guard let attributed = try? NSAttributedString(url: url, options: [.documentType: type],
                                                       documentAttributes: nil) else {
            throw ReadError.unreadable
        }
        return clip(Extract(title: nil, text: attributed.string, truncated: false, kind: kind))
    }

    private static func readPlain(_ url: URL) throws -> Extract {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw ReadError.unreadable }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: byteLimit + 1)) ?? Data()
        if data.prefix(8192).contains(0) { throw ReadError.binary }
        let truncated = data.count > byteLimit
        let text = String(decoding: data.prefix(byteLimit), as: UTF8.self)
        return Extract(title: nil, text: text, truncated: truncated, kind: "text")
    }

    /// Cuts the text to the byte limit without splitting a character.
    private static func clip(_ extract: Extract) -> Extract {
        guard extract.text.utf8.count > byteLimit else { return extract }
        var out = extract
        var text = extract.text
        while text.utf8.count > byteLimit { text.removeLast(max(1, (text.utf8.count - byteLimit) / 4)) }
        out.text = text
        out.truncated = true
        return out
    }
}
