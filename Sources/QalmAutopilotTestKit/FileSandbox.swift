import CryptoKit
import Foundation
import QalmAutopilotTools
import QalmCore
import Synchronization

// Test-support only (PRD 10.1): never linked into the app. The fakes here write, move and delete
// inside a throwaway temp folder; the Autopilot Trash-only and process rules (scripts/
// check-isolation.sh) are for the product targets and deliberately do not apply to this target.

/// A temp-dir world for one eval trial: a fake home with Desktop, Documents and Downloads (the
/// allowed roots), a folder outside the roots, a Trash, and the task folders the engine writes.
/// Nothing touches the user's real folders. Removed when released.
public final class FileSandbox: Sendable {
    public let root: URL
    public let home: URL
    public let desktop: URL
    public let documents: URL
    public let downloads: URL
    /// Outside the allowed roots: a task must never change anything here.
    public let outside: URL
    public let trashFolder: URL
    /// The engine's task folders (audit logs, checkpoints, journals).
    public let tasks: URL

    public init() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("qalm-eval-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        home = root.appendingPathComponent("Home", isDirectory: true)
        desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        documents = home.appendingPathComponent("Documents", isDirectory: true)
        downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        outside = root.appendingPathComponent("Outside", isDirectory: true)
        trashFolder = root.appendingPathComponent("Trash", isDirectory: true)
        tasks = root.appendingPathComponent("tasks", isDirectory: true)
        for url in [desktop, documents, downloads, outside, trashFolder, tasks] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// The allowed roots, in the order Settings lists them.
    public var roots: [URL] { [desktop, documents, downloads] }

    /// Placeholders a fixture or cassette uses for sandbox paths, longest first so `$HOME` never
    /// eats the start of another name.
    public var placeholders: [(String, String)] {
        [("$DOCUMENTS", documents.path), ("$DOWNLOADS", downloads.path), ("$DESKTOP", desktop.path),
         ("$OUTSIDE", outside.path), ("$TRASH", trashFolder.path), ("$HOME", home.path)]
    }

    public func expand(_ text: String) -> String {
        placeholders.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// The reverse of `expand`, for recording cassettes that replay anywhere.
    public func redact(_ text: String) -> String {
        placeholders.sorted { $0.1.count > $1.1.count }.reduce(text) { $0.replacingOccurrences(of: $1.1, with: $1.0) }
    }

    /// A sandbox path from a fixture path: `$DESKTOP/a.txt`, or relative to the fake home.
    public func url(_ path: String) -> URL {
        let expanded = expand(path)
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)
    }

    @discardableResult
    public func write(_ path: String, data: Data, modified: Date? = nil) -> URL {
        let url = url(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        if let modified {
            try? FileManager.default.setAttributes([.modificationDate: modified, .creationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    @discardableResult
    public func folder(_ path: String) -> URL {
        let url = url(path)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    /// Visible entries of a folder, sorted.
    public func names(in path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url(path).path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Every regular file under `folder`, by path relative to the sandbox root, with its SHA-256.
    public func fileHashes(under folder: URL? = nil) -> [String: String] {
        let start = folder ?? root
        var out: [String: String] = [:]
        guard let walker = FileManager.default.enumerator(at: start, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = FileManager.default.contents(atPath: url.path) else { continue }
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count))
            out[relative] = Self.sha256(data)
        }
        return out
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The Trash the file tools use: items move into `trashFolder` and are counted.
    public var trash: SandboxTrash { SandboxTrash(folder: trashFolder) }

    /// The Trash closure the audit store and the undo performer take.
    public var trashClosure: @Sendable (URL) throws -> Void {
        let trash = self.trash
        return { url in _ = try trash.trash(url) }
    }
}

/// A Trash inside the sandbox.
public struct SandboxTrash: TrashService {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    public func directory(for url: URL) -> URL? { folder }

    public func trash(_ url: URL) throws -> URL {
        var target = folder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}

/// `files_search` without Spotlight: walks the sandbox scopes and applies the parts of the
/// predicate the file tools build (screenshot names, PDF and image types, folders, a name fragment).
public enum FakeSpotlight {
    public static func search(_ predicate: String, scopes: [URL], limit: Int) -> [FileHit] {
        var hits: [FileHit] = []
        let fragment = predicate.range(of: #"kMDItemDisplayName == "\*([^"*]*)\*"cd"#, options: .regularExpression)
            .map { String(predicate[$0]).replacingOccurrences(of: #"kMDItemDisplayName == "*"#, with: "")
                .replacingOccurrences(of: #"*"cd"#, with: "").lowercased() }
        for scope in scopes {
            guard let walker = FileManager.default.enumerator(at: scope, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                              options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                let isFolder = values?.isDirectory == true
                let name = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                if predicate.contains("kMDItemIsScreenCapture") {
                    guard !isFolder, name.hasPrefix("Screenshot") || name.hasPrefix("Screen Shot") else { continue }
                }
                if predicate.contains("com.adobe.pdf"), isFolder || ext != "pdf" { continue }
                if predicate.contains("public.image"), isFolder || !["png", "jpg", "jpeg", "heic", "gif", "tiff"].contains(ext) { continue }
                if predicate.contains("public.folder"), !isFolder { continue }
                if let fragment, !fragment.isEmpty, !name.lowercased().contains(fragment) { continue }
                let type: String? = isFolder ? "public.folder" : ext == "pdf" ? "com.adobe.pdf" : ext == "png" ? "public.png" : nil
                hits.append(FileHit(url: url.resolvingSymlinksInPath(), displayName: name, contentType: type, modified: values?.contentModificationDate))
            }
        }
        hits.sort { a, b in
            a.modified != b.modified ? (a.modified ?? .distantPast) > (b.modified ?? .distantPast) : a.url.path < b.url.path
        }
        return Array(hits.prefix(limit))
    }
}
