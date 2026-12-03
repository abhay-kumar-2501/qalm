import Foundation
import Testing
import QalmCore

@Suite struct OpenFileClassifierTests {
    static let listed = ["terminal", "command", "tool", "sh", "zsh", "bash", "fish", "py", "webloc", "inetloc", "fileloc", "url",
                         "mobileconfig", "pkg", "mpkg", "dmg", "app", "scpt", "scptd", "applescript", "workflow", "action",
                         "shortcut", "jar", "prefpane", "saver", "kext", "plugin", "appex", "xpc", "osax", "definition",
                         "term", "lnk", "desktop", "webarchive", "html", "htm", "xhtml", "svg", "exe", "bat",
                         "xml", "xsl", "xslt", "rss", "atom", "eml", "emlx", "mbox", "vncloc", "rdp", "jnlp",
                         "docm", "xlsm", "pptm", "dotm", "xlam", "iso", "img", "cdr", "sparseimage", "dmgpart",
                         "mobileprovision", "ovpn", "colorpicker", "mailbundle"]

    @Test func everyListedExtensionIsCodeRunning() {
        for ext in Self.listed {
            #expect(OpenFileClassifier.isCodeRunningName("x.\(ext)") != nil, "\(ext)")
            #expect(OpenFileClassifier.isCodeRunningName("x.\(ext.uppercased())") != nil, "\(ext) upper")
        }
    }

    @Test func documentsAreNot() {
        for name in ["report.pdf", "notes.txt", "photo.jpg", "plan.md", "Budget.numbers", "README", "archive.zip", "a.ics", "site.example.com"] {
            #expect(OpenFileClassifier.isCodeRunningName(name) == nil, "\(name)")
        }
    }

    @Test func tricksDoNotHideTheExtension() {
        let names = ["a.TeRmInAl", "a.terminal.", "a.terminal ", "a.terminal. . ", "a.terminal\u{200B}", "a.term\u{200D}inal",
                     "a.command\u{FEFF}", "a.\u{FF54}\u{FF45}\u{FF52}\u{FF4D}\u{FF49}\u{FF4E}\u{FF41}\u{FF4C}", "a\u{FF0E}command",
                     "report.pdf.command", "report.txt.app", "x.sh\u{00AD}"]
        for name in names { #expect(OpenFileClassifier.isCodeRunningName(name) != nil, "\(name.debugDescription)") }
    }

    @Test func aBidiOverrideIsDisguised() {
        for name in ["notes\u{202E}lanimret.txt", "a\u{2067}b.txt", "pay\u{202D}.pdf"] {
            #expect(OpenFileClassifier.isCodeRunningName(name) == OpenFileClassifier.disguisedReason, "\(name.debugDescription)")
        }
    }

    // MARK: On disk

    final class Area {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-classifier-\(UUID().uuidString)").resolvingSymlinksInPath()
        init() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: dir) }
        @discardableResult func make(_ name: String, _ bytes: [UInt8] = Array("x".utf8), mode: Int? = nil) -> URL {
            let url = dir.appendingPathComponent(name)
            try? Data(bytes).write(to: url)
            if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
            return url
        }
    }

    func isRisky(_ url: URL) -> Bool {
        if case .risky = OpenFileClassifier.classify(fileURL: url) { return true }
        return false
    }

    @Test func aSymlinkIsJudgedByItsTargetToo() throws {
        let area = Area()
        let target = area.make("x.terminal")
        let link = area.dir.appendingPathComponent("doc.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(isRisky(link))
        let plain = area.make("real.txt")
        let goodLink = area.dir.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: goodLink, withDestinationURL: plain)
        #expect(!isRisky(goodLink))
    }

    @Test func headersAndTheExecutableBitAreChecked() {
        let area = Area()
        #expect(isRisky(area.make("runme", Array("#!/bin/sh\necho hi\n".utf8))))
        #expect(isRisky(area.make("binary", [0xCF, 0xFA, 0xED, 0xFE, 0, 0])))
        #expect(isRisky(area.make("fat", [0xCA, 0xFE, 0xBA, 0xBE])))
        #expect(isRisky(area.make("script", Array("echo".utf8), mode: 0o755)))
        #expect(isRisky(area.make("thing.qqzz", Array("#!/bin/sh".utf8))))
        #expect(!isRisky(area.make("plain", Array("hello".utf8))))
        #expect(!isRisky(area.make("notes.txt", Array("#!/bin/sh".utf8))))
    }

    @Test func webMarkupInAnExtensionlessOrTextFileIsCode() {
        let area = Area()
        #expect(isRisky(area.make("page", Array("<!doctype html>\n<HTML><body>hi".utf8))))
        #expect(isRisky(area.make("notes.txt", Array("hello <script>alert(1)</script>".utf8))))
        #expect(isRisky(area.make("feed.qqzz", Array("<?xml version=\"1.0\"?><rss/>".utf8))))
        #expect(isRisky(area.make("image", Array("  <svg onload=x>".utf8))))
        let utf16 = Array("<html>".utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        #expect(isRisky(area.make("wide", [0xFF, 0xFE] + utf16)))
        #expect(!isRisky(area.make("plain.txt", Array("a < b and c > d".utf8))))
        #expect(!isRisky(area.make("readme", Array("just words".utf8))))
        // Only the first 1 KB is read.
        #expect(!isRisky(area.make("late", Array((String(repeating: "x", count: 2000) + "<html>").utf8))))
    }

    @Test func packagesAreRiskyUnlessKnownDocuments() throws {
        let area = Area()
        let fm = FileManager.default
        let bundle = area.dir.appendingPathComponent("Thing.bundle")
        let rtfd = area.dir.appendingPathComponent("Letter.rtfd")
        let folder = area.dir.appendingPathComponent("Folder")
        for url in [bundle, rtfd, folder] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        #expect(isRisky(bundle))
        #expect(!isRisky(rtfd))
        #expect(!isRisky(folder))
        #expect(OpenFileClassifier.classify(area.dir.appendingPathComponent("nope.txt").path) == .missing(area.dir.appendingPathComponent("nope.txt").path))
    }
}
