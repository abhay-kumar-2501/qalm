import Foundation
import UniformTypeIdentifiers

/// Decides whether opening a path can run code or just shows a document. Shared by the chat's
/// `open_file` (risky asks first) and Autopilot (risky is refused, and never written).
///
/// Risky by name (after normalising the name, see `normalizedName`):
/// - apps and bundles: app, appex, xpc, plugin, bundle, framework, kext, prefpane, saver, osax,
///   qlgenerator, mdimporter, definition, wdgt, service, component, colorpicker, mailbundle;
/// - installers, disk images and profiles: pkg, mpkg, dmg, dmgpart, iso, img, cdr, sparseimage,
///   mobileconfig, configprofile, provisionprofile, mobileprovision;
/// - Office documents with macros: docm, dotm, xlsm, xlam, pptm;
/// - scripts and runners: sh, bash, zsh, csh, tcsh, ksh, fish, command, tool, terminal, term, py,
///   pyw, pyc, rb, pl, pm, php, js, mjs, cjs, jxa, lua, tcl, swift, ps1, vbs, ws, wsf, hta, exe,
///   msi, bat, cmd, scr, lnk, desktop, jar, class, scpt, scptd, applescript, workflow,
///   action, caction, shortcut, alfredworkflow;
/// - link files that open an address: webloc, inetloc, fileloc, url, afploc, ftploc, mailloc,
///   newsloc;
/// - pages a browser runs script in: html, htm, xhtml, xht, shtml, mht, mhtml, svg, svgz,
///   webarchive, xml, rss, atom (`webExtensions`: may be written as data, never opened);
/// - mail, remote sessions and style sheets that load or run remote content: eml, emlx, mbox,
///   vncloc, rdp, ica, jnlp, ovpn, xsl, xslt, safariextz;
/// - any name with a bidi override or isolate (a disguised extension).
/// On disk, also: Finder aliases, a symlink whose target is risky, packages that are not a known
/// document package, UTType apps/scripts/executables, and an executable file or one that starts
/// with `#!` or a Mach-O header when its extension is empty or unknown; and a file with an empty,
/// unknown or `txt` extension whose first 1 KB holds `<html`, `<script`, `<?xml` or `<svg` (a
/// browser would run it).
public enum OpenFileClassifier {
    public enum Target: Equatable, Sendable {
        case document(URL)
        case risky(URL, reason: String)
        case missing(String)
    }

    public static let applicationReason = "This is an application."
    public static let installerReason = "This is an installer or system extension."
    public static let codeReason = "This file can run code."
    public static let linkReason = "This link file opens an address."
    public static let webReason = "This web page can run scripts in a browser."
    public static let remoteReason = "This file opens a connection or loads remote content."
    public static let disguisedReason = "This name hides its real extension."

    public static let applicationExtensions: Set<String> = ["app", "appex", "xpc", "plugin", "bundle", "framework", "kext",
                                                            "prefpane", "saver", "osax", "qlgenerator", "mdimporter",
                                                            "definition", "wdgt", "service", "component", "colorpicker",
                                                            "mailbundle"]
    public static let installerExtensions: Set<String> = ["pkg", "mpkg", "dmg", "dmgpart", "iso", "img", "cdr", "sparseimage",
                                                          "mobileconfig", "configprofile", "provisionprofile", "mobileprovision"]
    public static let scriptExtensions: Set<String> = ["sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "command", "tool",
                                                       "terminal", "term", "py", "pyw", "pyc", "rb", "pl", "pm", "php", "js",
                                                       "mjs", "cjs", "jxa", "lua", "tcl", "swift", "ps1", "vbs", "ws", "wsf",
                                                       "hta", "exe", "msi", "bat", "cmd", "scr", "lnk", "desktop",
                                                       "jar", "class", "scpt", "scptd", "applescript", "workflow", "action",
                                                       "caction", "shortcut", "alfredworkflow",
                                                       "docm", "dotm", "xlsm", "xlam", "pptm"]
    public static let linkExtensions: Set<String> = ["webloc", "inetloc", "fileloc", "url", "afploc", "ftploc", "mailloc", "newsloc"]
    public static let webExtensions: Set<String> = ["html", "htm", "xhtml", "xht", "shtml", "mht", "mhtml", "svg", "svgz", "webarchive",
                                                    "xml", "rss", "atom"]
    public static let remoteExtensions: Set<String> = ["eml", "emlx", "mbox", "vncloc", "rdp", "ica", "jnlp", "ovpn", "xsl", "xslt", "safariextz"]
    /// Bundle and package types: a folder with one of these names would be loaded as code.
    public static let bundleExtensions: Set<String> = ["app", "appex", "framework", "bundle", "plugin", "kext", "prefpane", "saver",
                                                       "workflow", "action", "caction", "scptd", "pkg", "mpkg", "xpc", "qlgenerator",
                                                       "mdimporter", "osax", "wdgt", "service", "component", "definition",
                                                       "alfredworkflow", "colorpicker", "mailbundle"]
    /// Packages that are documents; any other package (bundle directory) is risky.
    public static let documentPackageExtensions: Set<String> = ["pages", "numbers", "key", "rtfd"]

    /// Bidi overrides and isolates: a name holding one is disguised.
    public static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    /// Invisible format characters dropped before reading the extension.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x200B...0x200F).contains(v) || (0x2060...0x2064).contains(v) || v == 0xFEFF || v == 0x00AD
            || v == 0x061C || v == 0x180E || isBidiControl(scalar)
    }

    /// NFKC, invisible characters removed, lowercased, trailing dots and spaces trimmed.
    public static func normalizedName(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: name.precomposedStringWithCompatibilityMapping.unicodeScalars.filter { !isInvisible($0) })
        var text = String(scalars).lowercased()
        while let last = text.unicodeScalars.last, last == "." || CharacterSet.whitespacesAndNewlines.contains(last) {
            text.unicodeScalars.removeLast()
        }
        return text
    }

    /// The normalised last extension of a file name, or "" when it has none.
    public static func normalizedExtension(_ name: String) -> String {
        let text = normalizedName(name)
        guard let dot = text.lastIndex(of: "."), dot != text.startIndex else { return "" }
        return String(text[text.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
    }

    /// Why a file with this name can run code when opened, or nil. Pure: no file system access.
    public static func isCodeRunningName(_ fileName: String) -> String? {
        if fileName.unicodeScalars.contains(where: isBidiControl) { return disguisedReason }
        let ext = normalizedExtension(fileName)
        if ext.isEmpty { return nil }
        if applicationExtensions.contains(ext) { return applicationReason }
        if installerExtensions.contains(ext) { return installerReason }
        if scriptExtensions.contains(ext) { return codeReason }
        if linkExtensions.contains(ext) { return linkReason }
        if webExtensions.contains(ext) { return webReason }
        if remoteExtensions.contains(ext) { return remoteReason }
        if let type = UTType(filenameExtension: ext), !type.isDynamic {
            if type.conforms(to: .application) || type.conforms(to: .applicationBundle) || type.conforms(to: .applicationExtension) {
                return applicationReason
            }
            if type.conforms(to: .script) || type.conforms(to: .shellScript) || type.conforms(to: .executable) { return codeReason }
            if type.conforms(to: .internetLocation) || type.conforms(to: .internetShortcut) { return linkReason }
        }
        return nil
    }

    public static func classify(_ path: String) -> Target {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~") {
            if scheme != "file" { return .risky(url, reason: "This is a \(scheme): link, not a file.") }
            return classify(fileURL: url)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return classify(fileURL: URL(fileURLWithPath: expanded).standardizedFileURL)
    }

    /// Classifies both the given name and, through any symlinks, the real item: risky if either is.
    public static func classify(fileURL url: URL) -> Target {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing(url.path) }
        if let reason = isCodeRunningName(url.lastPathComponent) { return .risky(url, reason: reason) }
        let link = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey])
        if link?.isAliasFile == true, link?.isSymbolicLink != true { return .risky(url, reason: "This is a Finder alias.") }
        let target = url.resolvingSymlinksInPath()
        if target.path != url.path, let reason = isCodeRunningName(target.lastPathComponent) {
            return .risky(url, reason: reason)
        }
        let values = try? target.resourceValues(forKeys: [.isApplicationKey, .isPackageKey, .isAliasFileKey])
        if values?.isApplication == true { return .risky(url, reason: applicationReason) }
        if values?.isAliasFile == true { return .risky(url, reason: "This is a Finder alias.") }
        let ext = normalizedExtension(target.lastPathComponent)
        if isDir.boolValue {
            if values?.isPackage == true, !documentPackageExtensions.contains(ext) {
                return .risky(url, reason: "This is a bundle that may hold code.")
            }
            return .document(url)
        }
        if fm.isExecutableFile(atPath: target.path) { return .risky(url, reason: "This file is executable.") }
        let unknown = ext.isEmpty || UTType(filenameExtension: ext)?.isDynamic != false
        if unknown || ext == "txt", startsWithCode(target, binaryAndShebang: unknown) {
            return .risky(url, reason: codeReason)
        }
        return .document(url)
    }

    static let markupMarkers = ["<html", "<script", "<?xml", "<svg"]

    /// True when the first 1 KB holds web markup a browser would run, or (`binaryAndShebang`) the
    /// file starts with `#!` or a Mach-O / universal binary magic number.
    static func startsWithCode(_ url: URL, binaryAndShebang: Bool) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 1024)) ?? Data())
        if binaryAndShebang {
            if head.count >= 2, head[0] == 0x23, head[1] == 0x21 { return true }
            let magics: Set<[UInt8]> = [[0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF], [0xCE, 0xFA, 0xED, 0xFE],
                                        [0xCF, 0xFA, 0xED, 0xFE], [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA]]
            if head.count >= 4, magics.contains(Array(head.prefix(4))) { return true }
        }
        // ASCII lowercased; zero bytes dropped so UTF-16 markup is caught too.
        let bytes = head.filter { $0 != 0 }.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
        let text = String(decoding: bytes, as: Unicode.ASCII.self)
        return markupMarkers.contains { text.contains($0) }
    }
}
