import Foundation
import QalmCore

/// A file found in a script folder: a runnable script or a refused one.
struct ScriptEntry: Identifiable, Equatable, Sendable {
    let url: URL
    let metadata: ScriptMetadata
    /// `@qalm.title`, else the file name without its extension.
    let title: String
    let refusal: ScriptRefusal?
    let contentHash: String
    let risks: [ScriptRiskFinding]
    /// The first 20 lines, for the confirmation.
    let head: String

    var id: String { url.path }
    var isRunnable: Bool { refusal == nil }
    /// "launcher.script.<file name>", the activity id of a silent run.
    var activityID: String { "launcher.script.\(url.lastPathComponent)" }
}

/// Reads one file into a `ScriptEntry`. Used by the scan and again right before every run, so a
/// script edited after the scan is judged by its current content and permissions.
enum ScriptInspector {
    static let maxBytes = 4 * 1024 * 1024
    static let headLines = 20

    static func inspect(_ url: URL, fileManager: FileManager = .default, currentUserID: UInt32 = getuid()) -> ScriptEntry {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        func refused(_ refusal: ScriptRefusal) -> ScriptEntry {
            ScriptEntry(url: url, metadata: ScriptMetadata(), title: fallbackTitle, refusal: refusal,
                        contentHash: "", risks: [], head: "")
        }
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return refused(.unreadable) }
        let type = attributes[.type] as? FileAttributeType
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? UInt32.max
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        if let refusal = ScriptRefusal.check(isRegularFile: type == .typeRegular, posixPermissions: permissions,
                                             ownerID: owner, currentUserID: currentUserID) {
            return refused(refusal)
        }
        guard size <= maxBytes else { return refused(.tooLarge) }
        guard let data = try? Data(contentsOf: url) else { return refused(.unreadable) }
        let text = String(decoding: data, as: UTF8.self)
        let metadata = ScriptMetadataParser.parse(text)
        let head = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(headLines).joined(separator: "\n")
        return ScriptEntry(url: url, metadata: metadata, title: metadata.title ?? fallbackTitle, refusal: nil,
                           contentHash: ScriptRisk.sha256(data), risks: ScriptRisk.scan(text), head: head)
    }
}

/// Script folders and what is in them. Rescans a folder only when its modification date has
/// changed (no file watcher); `refreshIfNeeded()` is called when the command bar asks for rows.
@MainActor final class ScriptCatalog {
    static let maxFilesPerFolder = 200

    static func defaultFolder(in settingsDirectory: URL) -> URL {
        settingsDirectory.appendingPathComponent("Scripts", isDirectory: true)
    }

    private struct Scan {
        var modified: Date?
        var entries: [ScriptEntry]
    }

    private let folders: @MainActor () -> [URL]
    private let fileManager: FileManager
    private var scans: [String: Scan] = [:]
    private(set) var entries: [ScriptEntry] = []
    /// How many folder scans ran (tests: a refresh with nothing changed scans nothing).
    private(set) var scanCount = 0

    init(folders: @escaping @MainActor () -> [URL], fileManager: FileManager = .default) {
        self.folders = folders
        self.fileManager = fileManager
    }

    /// The default folder plus `launcher.scriptFolders`, `~` expanded, duplicates removed.
    static func folders(settings: any SettingsStoring, settingsDirectory: URL) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for path in [defaultFolder(in: settingsDirectory).path] + settings.get(.launcherScriptFolders) {
            let expanded = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            if seen.insert(url.path).inserted { result.append(url) }
        }
        return result
    }

    func refreshIfNeeded() {
        let current = folders()
        let keys = Set(current.map(\.path))
        scans = scans.filter { keys.contains($0.key) }
        for folder in current {
            let modified = (try? fileManager.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
            if let scan = scans[folder.path], scan.modified == modified { continue }
            scans[folder.path] = Scan(modified: modified, entries: modified == nil ? [] : scan(folder))
        }
        entries = current.flatMap { scans[$0.path]?.entries ?? [] }
    }

    /// Forgets every scan so the next refresh reads all folders again.
    func invalidate() {
        scans = [:]
    }

    var runnable: [ScriptEntry] { entries.filter(\.isRunnable) }
    var refused: [ScriptEntry] { entries.filter { !$0.isRunnable } }

    /// A script by title (case-insensitive), file name, or path; only from the known folders.
    func find(_ name: String) -> ScriptEntry? {
        refreshIfNeeded()
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
        return entries.first { $0.url.path == trimmed || $0.url.standardizedFileURL.path == standardized }
            ?? entries.first { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }
            ?? entries.first { $0.url.lastPathComponent == trimmed }
    }

    private func scan(_ folder: URL) -> [ScriptEntry] {
        scanCount += 1
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return [] }
        var result: [ScriptEntry] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { continue }
            result.append(ScriptInspector.inspect(url, fileManager: fileManager))
            if result.count >= Self.maxFilesPerFolder { break }
        }
        return result
    }
}

extension ScriptCatalog: ScriptResolving {
    func scriptFileURL(named name: String) -> URL? { find(name)?.url }
}
