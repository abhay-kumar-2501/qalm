import CryptoKit
import Foundation
import AvionicsCore
import Observation

struct ClipboardStoreLimits: Equatable, Sendable {
    var maxUnpinned = ClipboardLimits.maxUnpinned
    var maxPinned = ClipboardLimits.maxPinned
    var maxTotalBytes = ClipboardLimits.maxTotalBytes
}

/// History on disk: `index.json` plus one blob file per item, directory mode 0700.
/// Memory holds the index and short previews only; blobs load on demand.
@MainActor @Observable final class ClipboardStore {
    private struct IndexFile: Codable {
        var version = 1
        var items: [ClipboardItem]
    }

    /// Newest first.
    private(set) var items: [ClipboardItem] = []

    @ObservationIgnored let directory: URL
    @ObservationIgnored var limits: ClipboardStoreLimits
    @ObservationIgnored private let log: Log
    @ObservationIgnored private let fileManager = FileManager.default

    init(directory: URL, limits: ClipboardStoreLimits = ClipboardStoreLimits(), log: Log = Log()) {
        self.directory = directory
        self.limits = limits
        self.log = log
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    var totalBytes: Int { items.reduce(0) { $0 + $1.byteSize } }
    var pinnedCount: Int { items.filter(\.isPinned).count }
    var unpinnedCount: Int { items.count - pinnedCount }

    // MARK: Loading

    /// Reads the index, drops entries whose blobs are gone and deletes orphan blobs.
    func load() {
        ensureDirectory()
        guard let data = try? Data(contentsOf: indexURL),
              let file = try? JSONDecoder.clipboard.decode(IndexFile.self, from: data) else {
            removeOrphans(keeping: [])
            return
        }
        items = file.items.filter { item in
            fileManager.fileExists(atPath: blobURL(item.blob).path)
                && (item.plainBlob.map { fileManager.fileExists(atPath: blobURL($0).path) } ?? true)
        }
        removeOrphans(keeping: Set(items.flatMap { [$0.blob] + ($0.plainBlob.map { [$0] } ?? []) }))
        if items.count != file.items.count { writeIndex() }
    }

    // MARK: Adding

    /// Records captured content. An identical consecutive item only refreshes the timestamp.
    @discardableResult
    func add(_ content: CapturedContent, source: SourceApp?, now: Date = Date()) -> ClipboardItem? {
        ensureDirectory()
        let hash = Self.hash(of: content)
        if let index = items.indices.first, items[index].hash == hash {
            items[index].date = now
            items[index].sourceName = source?.name ?? items[index].sourceName
            items[index].sourceBundleID = source?.bundleID ?? items[index].sourceBundleID
            writeIndex()
            return items[index]
        }

        let id = UUID()
        let blobName = id.uuidString + ".bin"
        guard writeBlob(content.data, named: blobName) else { return nil }
        var plainName: String?
        var size = content.data.count
        if let plain = content.plain {
            let plainData = Data(plain.utf8)
            let name = id.uuidString + ".txt"
            guard writeBlob(plainData, named: name) else {
                removeBlob(blobName)
                return nil
            }
            plainName = name
            size += plainData.count
        }
        let item = ClipboardItem(
            id: id, kind: content.kind, date: now, preview: content.preview, detail: content.detail,
            sourceName: source?.name, sourceBundleID: source?.bundleID, hash: hash,
            blob: blobName, plainBlob: plainName, byteSize: size, isPinned: false)
        items.insert(item, at: 0)
        evict()
        writeIndex()
        return items.contains(where: { $0.id == id }) ? item : nil
    }

    // MARK: Reading payloads

    func data(for item: ClipboardItem) -> Data? {
        try? Data(contentsOf: blobURL(item.blob))
    }

    /// Plain text of a text or rich-text item.
    func plainText(for item: ClipboardItem) -> String? {
        switch item.kind {
        case .text:
            return data(for: item).flatMap { String(data: $0, encoding: .utf8) }
        case .richText:
            guard let name = item.plainBlob else { return nil }
            return (try? Data(contentsOf: blobURL(name))).flatMap { String(data: $0, encoding: .utf8) }
        case .files:
            return fileURLs(for: item).map(\.path).joined(separator: "\n")
        case .image:
            return nil
        }
    }

    func fileURLs(for item: ClipboardItem) -> [URL] {
        guard item.kind == .files, let data = data(for: item),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { URL(string: String($0)) }
    }

    /// The pasteboard payload for an item, or nil if its blob is unreadable.
    func pasteContent(for item: ClipboardItem) -> PasteContent? {
        switch item.kind {
        case .text:
            return plainText(for: item).map(PasteContent.text)
        case .richText:
            guard let rtf = data(for: item) else { return nil }
            return .rich(rtf: rtf, plain: plainText(for: item) ?? item.preview)
        case .image:
            return data(for: item).map(PasteContent.image)
        case .files:
            let urls = fileURLs(for: item)
            return urls.isEmpty ? nil : .files(urls)
        }
    }

    // MARK: Editing

    func delete(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        remove(items[index])
        items.remove(at: index)
        writeIndex()
    }

    /// Returns false when pinning would exceed the pinned cap.
    @discardableResult
    func setPinned(id: UUID, _ pinned: Bool) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        if items[index].isPinned == pinned { return true }
        if pinned && pinnedCount >= limits.maxPinned { return false }
        items[index].isPinned = pinned
        if !pinned { evict() }
        writeIndex()
        return true
    }

    /// Moves an item to the top (used after it was picked).
    func touch(id: UUID, now: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.date = now
        items.insert(item, at: 0)
        writeIndex()
    }

    /// Deletes every unpinned item and its blobs.
    func clearUnpinned() {
        for item in items where !item.isPinned { remove(item) }
        items.removeAll { !$0.isPinned }
        writeIndex()
    }

    // MARK: Internals

    /// Evicts the oldest unpinned items until both caps hold. Pinned items are exempt.
    private func evict() {
        while unpinnedCount > limits.maxUnpinned || totalBytes > limits.maxTotalBytes {
            guard let index = items.lastIndex(where: { !$0.isPinned }) else { break }
            remove(items[index])
            items.remove(at: index)
        }
    }

    private func remove(_ item: ClipboardItem) {
        removeBlob(item.blob)
        if let plain = item.plainBlob { removeBlob(plain) }
    }

    private func blobURL(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func ensureDirectory() {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            log.error("Could not create the clipboard folder: \(error.localizedDescription)", category: "clipboard")
        }
    }

    private func writeBlob(_ data: Data, named name: String) -> Bool {
        let ok = fileManager.createFile(atPath: blobURL(name).path, contents: data,
                                        attributes: [.posixPermissions: 0o600])
        if !ok { log.error("Could not write a clipboard blob", category: "clipboard") }
        return ok
    }

    private func removeBlob(_ name: String) {
        try? fileManager.removeItem(at: blobURL(name))
    }

    private func writeIndex() {
        do {
            let data = try JSONEncoder.clipboard.encode(IndexFile(items: items))
            try data.write(to: indexURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
        } catch {
            log.error("Could not write the clipboard index: \(error.localizedDescription)", category: "clipboard")
        }
    }

    private func removeOrphans(keeping names: Set<String>) {
        guard let files = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where file != "index.json" && !names.contains(file) {
            try? fileManager.removeItem(at: blobURL(file))
        }
    }

    static func hash(of content: CapturedContent) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(content.kind.rawValue.utf8))
        hasher.update(data: content.data)
        if let plain = content.plain { hasher.update(data: Data(plain.utf8)) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension JSONEncoder {
    fileprivate static var clipboard: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    fileprivate static var clipboard: JSONDecoder {
        let decoder = JSONDecoder()
        return decoder
    }
}
