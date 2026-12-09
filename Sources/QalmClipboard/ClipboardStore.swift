import CryptoKit
import Foundation
import ImageIO
import QalmCore
import Observation

struct ClipboardStoreLimits: Equatable, Sendable {
    var maxUnpinned = ClipboardLimits.maxUnpinned
    var maxPinned = ClipboardLimits.maxPinned
    /// Bytes of the unpinned items. Pinned items have their own budget: they can't be evicted,
    /// so counting them here could leave no room for new copies.
    var maxTotalBytes = ClipboardLimits.maxTotalBytes
    /// Bytes of the pinned items; pinning more is refused.
    var maxPinnedBytes = 50 * 1024 * 1024
    /// Unpinned items last used longer ago than this are deleted. Nil keeps them until the count
    /// or size cap evicts them. The feature sets it from `clipboard.maxAgeDays` (default 7 days).
    var maxAge: TimeInterval?
}

/// History on disk: `index.json` plus one blob file per item, directory mode 0700, excluded
/// from backups. Memory holds the index and short previews only; blobs load on demand.
///
/// Retention: at most `limits.maxUnpinned` unpinned items taking `limits.maxTotalBytes`, and
/// none older than `limits.maxAge` (by last use). Pinned items are exempt from these caps because
/// the user chose to keep them; they have their own count and byte caps, checked when pinning.
/// Nothing that looks like a secret is ever kept, pinned or not: `add` refuses it and `load`
/// purges any left by an older version.
///
/// "Copy as file" images go in `Temporary/`, one folder each: removed by Clear History, and at
/// launch or the next such copy once they are a day old; never while still on the clipboard.
///
/// Copying something already in the history moves that item to the top instead of adding a
/// second copy. Search looks at the first `ClipboardLimits.searchPrefixBytes` of long text items
/// through an in-memory index capped at `ClipboardLimits.searchIndexBudget`.
@MainActor @Observable final class ClipboardStore {
    private struct IndexFile: Codable {
        /// 2: written by the version that skips secrets. A version-1 index gets a one-time scan.
        /// 3: items may carry `extrasBlob` (the other pasteboard types). Older items load as they
        /// are and paste back their primary type only.
        static let currentVersion = 3
        /// The first version whose payloads were all screened for secrets.
        static let screenedVersion = 2
        var version = IndexFile.currentVersion
        /// `SecretDetector.version` the stored payloads were screened with. When the rules
        /// change, every payload (extras included) is scanned again once. Nil before version 3.
        var detectorVersion: Int? = SecretDetector.version
        var items: [ClipboardItem]
    }

    /// The index as read from disk: the header, and each item decoded on its own so one
    /// malformed entry costs only itself, never the whole history.
    private struct LenientIndex: Decodable {
        var version: Int
        var detectorVersion: Int?
        var items: [ClipboardItem]
        /// Entries that could not be decoded.
        var skipped: Int

        private struct Slot: Decodable {
            let item: ClipboardItem?
            init(from decoder: Decoder) throws { item = try? ClipboardItem(from: decoder) }
        }

        private enum Keys: String, CodingKey { case version, detectorVersion, items }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            version = (try? c.decode(Int.self, forKey: .version)) ?? 1
            detectorVersion = try? c.decode(Int.self, forKey: .detectorVersion)
            let slots = try c.decode([Slot].self, forKey: .items)
            items = slots.compactMap(\.item)
            skipped = slots.count - items.count
        }
    }

    /// Newest first.
    private(set) var items: [ClipboardItem] = []
    /// Bumped when search prefixes of stored items finish loading, so an open panel re-ranks.
    private(set) var searchRevision = 0

    @ObservationIgnored let directory: URL
    @ObservationIgnored var limits: ClipboardStoreLimits
    @ObservationIgnored private let log: Log
    @ObservationIgnored private let fileManager = FileManager.default
    /// The classifier's path rule; tests substitute a fake.
    @ObservationIgnored var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    /// The file URLs on the clipboard now: a "Copy as file" image still there is never deleted.
    /// The feature reads the pasteboard; tests substitute a list.
    @ObservationIgnored var clipboardFileURLs: @MainActor () -> [URL] = { [] }
    /// Set when items changed in memory but not yet on disk (lazy classification, or an index
    /// write waiting out `indexWriteDelay`).
    @ObservationIgnored private(set) var hasPendingIndexWrite = false
    /// Seconds an index write waits so a burst of changes costs one rewrite. 0 writes at once.
    @ObservationIgnored let indexWriteDelay: TimeInterval
    @ObservationIgnored private let clock: () -> Date
    /// The index could not be read at the last `load()`: older items were set aside. The feature
    /// shows one notice for it.
    @ObservationIgnored private(set) var indexWasUnreadable = false
    /// Copies of a damaged index kept next to it: at most this many, each for at most a week.
    static let maxCorruptCopies = 2
    static let corruptCopyLifetime: TimeInterval = 7 * 86_400
    static let corruptPrefix = "index.json.corrupt-"
    @ObservationIgnored private var indexWriteScheduled = false
    /// Index rewrites since launch (the disk budget test reads it).
    @ObservationIgnored private(set) var indexWriteCount = 0
    /// Lowercased UTF-8 prefixes of long text items, for search. Memory only, never on disk.
    @ObservationIgnored private var searchPrefixes: [UUID: ContiguousArray<UInt8>] = [:]
    /// Bytes held by `searchPrefixes`; at most `searchIndexBudget`.
    @ObservationIgnored private(set) var searchIndexBytes = 0
    @ObservationIgnored var searchIndexBudget = ClipboardLimits.searchIndexBudget
    /// Reads the prefixes of items loaded from disk, off the main actor.
    @ObservationIgnored private(set) var searchIndexLoad: Task<Void, Never>?

    init(directory: URL, limits: ClipboardStoreLimits = ClipboardStoreLimits(), log: Log = Log(),
         indexWriteDelay: TimeInterval = 0, clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.directory = directory
        self.limits = limits
        self.log = log
        self.indexWriteDelay = indexWriteDelay
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    var totalBytes: Int { items.reduce(0) { $0 + $1.byteSize } }
    var pinnedBytes: Int { items.reduce(0) { $1.isPinned ? $0 + $1.byteSize : $0 } }
    var unpinnedBytes: Int { totalBytes - pinnedBytes }
    var pinnedCount: Int { items.filter(\.isPinned).count }
    var unpinnedCount: Int { items.count - pinnedCount }

    // MARK: Loading

    /// Reads the index, drops entries whose blobs are gone and deletes orphan blobs.
    func load() {
        ensureDirectory()
        indexWasUnreadable = false
        pruneCorruptCopies()
        removeStaleTemporaryFiles()
        guard fileManager.fileExists(atPath: indexURL.path) else {
            removeOrphans(keeping: [])
            return
        }
        guard let data = try? Data(contentsOf: indexURL),
              let file = try? JSONDecoder.clipboard.decode(LenientIndex.self, from: data) else {
            // Unreadable or not an index at all: set it aside and start empty, but leave every
            // item file where it is so nothing is lost for good.
            log.error("The clipboard index is unreadable; keeping a copy and starting empty", category: "clipboard")
            setIndexAside(move: true)
            indexWasUnreadable = true
            return
        }
        if file.skipped > 0 {
            log.error("\(file.skipped) clipboard entries were unreadable and skipped", category: "clipboard")
            setIndexAside(move: false)
        }
        items = file.items.filter { item in
            blobNames(of: item).allSatisfy { fileManager.fileExists(atPath: blobURL($0).path) }
        }
        // Secrets stored by a version before the detector: previews every launch (cheap), and
        // the payloads once, when the index predates it.
        let fullScan = file.version < IndexFile.screenedVersion
            || (file.detectorVersion.map { $0 < SecretDetector.version } ?? false)
        // A secret's files go now, not in a later sweep (the sweep may be switched off by a damaged index).
        let secrets = items.filter { SecretDetector.looksSecret($0.preview) || (fullScan && storedPayloadLooksSecret($0)) }
        for item in secrets { blobNames(of: item).forEach(removeBlob) }
        let secretIDs = Set(secrets.map(\.id))
        items.removeAll { secretIDs.contains($0.id) }
        // With an entry skipped, its files are not "orphans": keep them all this time.
        if file.skipped == 0 { removeOrphans(keeping: Set(items.flatMap(blobNames(of:)))) }
        let expired = removeExpired(now: Date())
        if file.skipped > 0 || items.count != file.items.count || fullScan || file.version < IndexFile.currentVersion || expired > 0 {
            writeIndex()
        }
        loadSearchPrefixes()
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    /// Keeps the damaged index as `index.json.corrupt-<UTC timestamp>-<nn>` (moved, or copied when
    /// the readable items are about to be written back over it).
    private func setIndexAside(move: Bool) {
        let stamp = Self.stampFormatter.string(from: clock())
        var n = 1
        var target = directory.appendingPathComponent(String(format: "\(Self.corruptPrefix)\(stamp)-%02d", n))
        while fileManager.fileExists(atPath: target.path) {
            n += 1
            target = directory.appendingPathComponent(String(format: "\(Self.corruptPrefix)\(stamp)-%02d", n))
        }
        if move { try? fileManager.moveItem(at: indexURL, to: target) } else { try? fileManager.copyItem(at: indexURL, to: target) }
        pruneCorruptCopies()
    }

    private func corruptCopies() -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(Self.corruptPrefix) }.sorted()
    }

    /// Deletes copies older than a week, then all but the newest `maxCorruptCopies`.
    private func pruneCorruptCopies() {
        let cutoff = clock().addingTimeInterval(-Self.corruptCopyLifetime)
        var keep: [String] = []
        for name in corruptCopies() {
            let stamp = String(name.dropFirst(Self.corruptPrefix.count).prefix(16))
            let date = Self.stampFormatter.date(from: stamp)
                ?? (try? fileManager.attributesOfItem(atPath: blobURL(name).path))?[.modificationDate] as? Date
            if let date, date < cutoff { removeBlob(name) } else { keep.append(name) }
        }
        for name in keep.dropLast(Self.maxCorruptCopies) { removeBlob(name) }
    }

    /// Every file an item owns.
    private func blobNames(of item: ClipboardItem) -> [String] {
        [item.blob] + [item.plainBlob, item.extrasBlob].compactMap { $0 }
    }

    /// The capture scanner over everything an item stored: the text blob, both blobs of a
    /// rich-text item (raw RTF and plain text), and all of its extra types, each to the end.
    private func storedPayloadLooksSecret(_ item: ClipboardItem) -> Bool {
        if extras(for: item).contains(where: ClipboardFilter.extraLooksSecret) { return true }
        let names: [String]
        switch item.kind {
        case .text: names = [item.blob]
        case .richText: names = [item.blob] + (item.plainBlob.map { [$0] } ?? [])
        case .image, .files: return false
        }
        return names.contains { name in
            (try? Data(contentsOf: blobURL(name))).map(ClipboardFilter.bytesLookSecret) ?? false
        }
    }

    // MARK: Adding

    /// Records captured content. Content already in the history (same hash, anywhere in the
    /// list) moves that item to the top with a fresh timestamp instead of adding a duplicate.
    /// `hash` is `Self.hash(of: content)` when the caller already computed it off the main actor.
    /// Content that looks like a secret is refused: nothing is written, not even a preview.
    /// This overload always scans; the capture path uses `add(_ prepared:)`, whose type proves
    /// the scan already ran off the main actor.
    @discardableResult
    func add(_ content: CapturedContent, source: SourceApp?, now: Date = Date(),
             hash precomputed: String? = nil) -> ClipboardItem? {
        guard !ClipboardFilter.looksSecret(content) else { return nil }
        return insert(content, source: source, now: now, hash: precomputed,
                      extrasData: Self.encodeExtras(content.extras))
    }

    /// Records a capture that `RawCapture.prepare()` already screened, so nothing is scanned
    /// again on the main thread.
    @discardableResult
    func add(_ prepared: PreparedCapture, source: SourceApp?, now: Date = Date()) -> ClipboardItem? {
        insert(prepared.content, source: source, now: now, hash: prepared.hash, extrasData: prepared.extrasData)
    }

    /// The only writer of new items. Callers must have screened `content`.
    private func insert(_ content: CapturedContent, source: SourceApp?, now: Date,
                        hash precomputed: String?, extrasData: Data?) -> ClipboardItem? {
        ensureDirectory()
        let hash = precomputed ?? Self.hash(of: content)
        if let index = items.firstIndex(where: { $0.hash == hash }) {
            var item = items.remove(at: index)
            item.date = now
            item.sourceName = source?.name ?? item.sourceName
            item.sourceBundleID = source?.bundleID ?? item.sourceBundleID
            replaceExtras(of: &item, with: extrasData)
            items.insert(item, at: 0)
            evict()
            scheduleIndexWrite()
            return items.first?.id == item.id ? item : nil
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
        var extrasName: String?
        if let extrasData {
            let name = id.uuidString + ".types"
            guard writeBlob(extrasData, named: name) else {
                removeBlob(blobName)
                if let plainName { removeBlob(plainName) }
                return nil
            }
            extrasName = name
            size += extrasData.count
        }
        var item = ClipboardItem(
            id: id, kind: content.kind, date: now, preview: content.preview, detail: content.detail,
            sourceName: source?.name, sourceBundleID: source?.bundleID, hash: hash,
            blob: blobName, plainBlob: plainName, byteSize: size, isPinned: false)
        item.extrasBlob = extrasName
        let plain = content.kind == .text ? String(data: content.data, encoding: .utf8) : content.plain
        let result = ClipboardClassifier.classify(kind: content.kind, preview: content.preview, plain: plain,
                                                  fileExists: fileExists)
        item.flavor = result.flavor
        item.language = result.language
        item.firstCopied = now
        if content.kind == .image, let size = Self.pixelSize(of: content.data) {
            item.pixelWidth = size.width
            item.pixelHeight = size.height
        }
        items.insert(item, at: 0)
        if let plain { setSearchPrefix(Data(plain.utf8.prefix(ClipboardLimits.searchPrefixBytes)), for: id) }
        evict()
        removeExpired(now: now)
        scheduleIndexWrite()
        return items.contains(where: { $0.id == id }) ? item : nil
    }

    // MARK: Reading payloads

    func data(for item: ClipboardItem) -> Data? {
        try? Data(contentsOf: blobURL(item.blob))
    }

    /// The payload file, for readers that load off the main actor.
    func blobURL(for item: ClipboardItem) -> URL { blobURL(item.blob) }

    /// The plain-text companion file of a rich-text item.
    func plainBlobURL(for item: ClipboardItem) -> URL? { item.plainBlob.map { blobURL($0) } }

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

    /// The same content copied again: its extra types (HTML with fresh ids, say) replace the
    /// stored ones, since the hash covers only the primary content.
    private func replaceExtras(of item: inout ClipboardItem, with data: Data?) {
        if let old = item.extrasBlob {
            let oldSize = (try? fileManager.attributesOfItem(atPath: blobURL(old).path)[.size] as? Int) ?? 0
            removeBlob(old)
            item.byteSize -= oldSize
            item.extrasBlob = nil
        }
        guard let data else { return }
        let name = item.id.uuidString + ".types"
        guard writeBlob(data, named: name) else { return }
        item.extrasBlob = name
        item.byteSize += data.count
    }

    /// The other pasteboard types stored with an item (empty for older items).
    func extras(for item: ClipboardItem) -> [PasteboardRepresentation] {
        guard let name = item.extrasBlob, let data = try? Data(contentsOf: blobURL(name)) else { return [] }
        return (try? PropertyListDecoder().decode([PasteboardRepresentation].self, from: data)) ?? []
    }

    /// The pasteboard payload for an item, or nil if its blob is unreadable: the primary content
    /// plus every other type copied with it.
    func pasteContent(for item: ClipboardItem) -> PasteContent? {
        guard let primary = primaryPasteContent(for: item) else { return nil }
        let extras = extras(for: item)
        return extras.isEmpty ? primary : .withExtras(primary, extras)
    }

    private func primaryPasteContent(for item: ClipboardItem) -> PasteContent? {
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
        scheduleIndexWrite()
    }

    /// Returns false when pinning would exceed the pinned cap.
    @discardableResult
    func setPinned(id: UUID, _ pinned: Bool) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        if items[index].isPinned == pinned { return true }
        if pinned && !canPin(items[index]) { return false }
        items[index].isPinned = pinned
        if !pinned { evict() }
        scheduleIndexWrite()
        return true
    }

    /// Whether pinning `item` stays within the pinned count and byte caps.
    func canPin(_ item: ClipboardItem) -> Bool {
        pinnedCount < limits.maxPinned && pinnedBytes + item.byteSize <= limits.maxPinnedBytes
    }

    /// Moves an item to the top (used after it was picked).
    func touch(id: UUID, now: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.date = now
        item.useCount = (item.useCount ?? 0) + 1
        items.insert(item, at: 0)
        scheduleIndexWrite()
    }

    // MARK: Lazy classification (items stored before flavours existed)

    /// Classifies one item that has no flavour yet, in memory; `flushPendingIndexWrite()` puts
    /// it on disk. Returns the updated item, or nil when there was nothing to do.
    @discardableResult
    func classifyIfNeeded(id: UUID) -> ClipboardItem? {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].flavor == nil else { return nil }
        let item = items[index]
        let plain = item.kind == .text ? plainText(for: item) : nil
        let result = ClipboardClassifier.classify(kind: item.kind, preview: item.preview, plain: plain,
                                                  fileExists: fileExists)
        items[index].flavor = result.flavor
        items[index].language = result.language
        if item.kind == .image, item.pixelWidth == nil, let data = data(for: item), let size = Self.pixelSize(of: data) {
            items[index].pixelWidth = size.width
            items[index].pixelHeight = size.height
        }
        hasPendingIndexWrite = true
        return items[index]
    }

    /// IDs of items still waiting for a flavour, newest first.
    var unclassifiedIDs: [UUID] { items.filter { $0.flavor == nil }.map(\.id) }

    func flushPendingIndexWrite() {
        guard hasPendingIndexWrite else { return }
        writeIndex()
    }

    /// Writes the index now, or once `indexWriteDelay` has passed since the first unsaved
    /// change. `flushPendingIndexWrite()` (feature stop, quit) writes anything still waiting.
    private func scheduleIndexWrite() {
        guard indexWriteDelay > 0 else { return writeIndex() }
        hasPendingIndexWrite = true
        guard !indexWriteScheduled else { return }
        indexWriteScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + indexWriteDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.indexWriteScheduled = false
                self.flushPendingIndexWrite()
            }
        }
    }

    // MARK: Undoable delete (ClipboardUndo)

    /// Removes an item from the index but keeps its blobs, so it can be restored.
    func removeEntryKeepingBlobs(id: UUID) -> (item: ClipboardItem, index: Int)? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        scheduleIndexWrite()
        return (item, index)
    }

    /// Puts a removed entry back where it was (clamped), if its blob is still there.
    @discardableResult
    func restoreEntry(_ item: ClipboardItem, at index: Int) -> Bool {
        guard !items.contains(where: { $0.id == item.id }),
              fileManager.fileExists(atPath: blobURL(item.blob).path) else { return false }
        items.insert(item, at: min(max(index, 0), items.count))
        scheduleIndexWrite()
        return true
    }

    /// Deletes the blobs of an entry already removed from the index.
    func removeBlobs(of item: ClipboardItem) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        remove(item)
    }

    /// Deletes every unpinned item and its blobs.
    func clearUnpinned() {
        for item in items where !item.isPinned { remove(item) }
        items.removeAll { !$0.isPinned }
        // "Clear history" means all of it: the set-aside copies of a damaged index go too, and so
        // do the item files only those copies still referenced (the sweep is allowed again).
        corruptCopies().forEach(removeBlob)
        removeOrphans(keeping: Set(items.flatMap(blobNames(of:))))
        removeTemporaryFolders(olderThan: nil)
        scheduleIndexWrite()
    }

    // MARK: Copy as file

    static let temporaryFolderName = "Temporary"
    /// A "Copy as file" image is kept this long, enough to paste it somewhere.
    static let temporaryFileLifetime: TimeInterval = 86_400

    var temporaryDirectory: URL { directory.appendingPathComponent(Self.temporaryFolderName, isDirectory: true) }

    /// Writes an image item to a file of its own ("Image 1200x800.png" in a fresh folder, so two
    /// images of one size never share a name) and returns it. Private to this user, like the
    /// history; nil when the image can't be read or written.
    func temporaryImageFile(for item: ClipboardItem) -> URL? {
        guard item.kind == .image, let data = data(for: item) else { return nil }
        ensureDirectory()
        removeStaleTemporaryFiles()
        let folder = temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            log.error("Could not create a folder for a copied image", category: "clipboard")
            return nil
        }
        let name = item.pixelWidth.flatMap { w in item.pixelHeight.map { h in "Image \(w)x\(h).png" } } ?? "Image.png"
        let url = folder.appendingPathComponent(name)
        guard fileManager.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            try? fileManager.removeItem(at: folder)
            log.error("Could not write a copied image", category: "clipboard")
            return nil
        }
        return url
    }

    /// Deletes "Copy as file" folders older than `temporaryFileLifetime`.
    private func removeStaleTemporaryFiles() {
        removeTemporaryFolders(olderThan: clock().addingTimeInterval(-Self.temporaryFileLifetime))
    }

    /// Deletes "Copy as file" folders (nil cutoff: all of them), except one holding a file that
    /// is on the clipboard right now, so a paste still finds it.
    private func removeTemporaryFolders(olderThan cutoff: Date?) {
        guard let folders = try? fileManager.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil),
              !folders.isEmpty else { return }
        let inUse = Set(clipboardFileURLs().map { $0.deletingLastPathComponent().resolvingSymlinksInPath().path })
        for folder in folders where !inUse.contains(folder.resolvingSymlinksInPath().path) {
            if let cutoff {
                let date = (try? fileManager.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
                guard date.map({ $0 < cutoff }) ?? true else { continue }
            }
            try? fileManager.removeItem(at: folder)
        }
    }

    // MARK: Retention

    /// Deletes unpinned items (and their blobs) last used before `now - limits.maxAge`.
    /// Returns how many went. Runs on every capture, at load, when the panel opens, on wake and
    /// when the setting changes.
    @discardableResult
    func pruneExpired(now: Date = Date()) -> Int {
        let removed = removeExpired(now: now)
        if removed > 0 { scheduleIndexWrite() }
        return removed
    }

    @discardableResult
    private func removeExpired(now: Date) -> Int {
        guard let maxAge = limits.maxAge else { return 0 }
        let cutoff = now.addingTimeInterval(-maxAge)
        let expired = items.filter { !$0.isPinned && $0.date < cutoff }
        guard !expired.isEmpty else { return 0 }
        for item in expired { remove(item) }
        let ids = Set(expired.map(\.id))
        items.removeAll { ids.contains($0.id) }
        return expired.count
    }

    // MARK: Internals

    /// Evicts the oldest unpinned items until both caps hold. Pinned items are exempt and are
    /// not counted, so they can never crowd out new copies.
    private func evict() {
        while unpinnedCount > limits.maxUnpinned || unpinnedBytes > limits.maxTotalBytes {
            guard let index = items.lastIndex(where: { !$0.isPinned }) else { break }
            remove(items[index])
            items.remove(at: index)
        }
    }

    private func remove(_ item: ClipboardItem) {
        for name in blobNames(of: item) { removeBlob(name) }
        removeSearchPrefix(for: item.id)
    }

    // MARK: Search index (memory only)

    /// The lowercased first `searchPrefixBytes` of a long text item, or nil (short items are
    /// covered by their preview; items over the memory budget fall back to it too).
    func searchPrefix(for id: UUID) -> ContiguousArray<UInt8>? { searchPrefixes[id] }

    /// Indexes text longer than the preview. Over the budget, the oldest items' prefixes go.
    private func setSearchPrefix(_ data: Data, for id: UUID) {
        guard data.count > ClipboardLimits.previewLength else { return }
        let lowered = ContiguousArray(String(decoding: data, as: UTF8.self).lowercased().utf8
            .prefix(ClipboardLimits.searchPrefixBytes))
        removeSearchPrefix(for: id)
        guard lowered.count <= searchIndexBudget else { return }
        searchPrefixes[id] = lowered
        searchIndexBytes += lowered.count
        guard searchIndexBytes > searchIndexBudget else { return }
        // One pass each: entries of items no longer listed (a delete waiting for undo), then
        // the oldest items, until the index fits.
        let listed = Set(items.map(\.id))
        for key in searchPrefixes.keys.filter({ $0 != id && !listed.contains($0) }) {
            removeSearchPrefix(for: key)
            if searchIndexBytes <= searchIndexBudget { return }
        }
        for item in items.reversed() where item.id != id && searchPrefixes[item.id] != nil {
            removeSearchPrefix(for: item.id)
            if searchIndexBytes <= searchIndexBudget { return }
        }
    }

    private func removeSearchPrefix(for id: UUID) {
        guard let old = searchPrefixes.removeValue(forKey: id) else { return }
        searchIndexBytes -= old.count
    }

    /// Reads the first bytes of each long text item off the main actor after `load()`.
    private func loadSearchPrefixes() {
        let requests: [(UUID, URL)] = items.compactMap { item in
            guard item.byteSize > ClipboardLimits.previewLength else { return nil }
            switch item.kind {
            case .text: return (item.id, blobURL(item.blob))
            case .richText: return item.plainBlob.map { (item.id, blobURL($0)) }
            case .image, .files: return nil
            }
        }
        guard !requests.isEmpty else { return }
        searchIndexLoad = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) { () -> [(UUID, Data)] in
                requests.compactMap { id, url in
                    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? handle.close() }
                    return (try? handle.read(upToCount: ClipboardLimits.searchPrefixBytes)).flatMap { $0 }.map { (id, $0) }
                }
            }.value
            guard let self else { return }
            let present = Set(self.items.map(\.id))
            // Newest last, so the budget keeps the newest items when it is tight.
            for (id, data) in loaded.reversed() where present.contains(id) && self.searchPrefixes[id] == nil {
                self.setSearchPrefix(data, for: id)
            }
            self.searchRevision += 1
        }
    }

    private func blobURL(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func ensureDirectory() {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            // Clipboard history stays on this Mac: not in Time Machine or other backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = directory
            try url.setResourceValues(values)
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
        hasPendingIndexWrite = false
        indexWriteCount += 1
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
        // A damaged index was set aside: its item files may still be wanted, so never sweep while
        // any such copy exists (on this launch or any later one).
        if files.contains(where: { $0.hasPrefix(Self.corruptPrefix) }) { return }
        for file in files where !file.hasPrefix("index.json") && !names.contains(file) && file != Self.temporaryFolderName {
            try? fileManager.removeItem(at: blobURL(file))
        }
    }

    /// Pixel width and height from the image header, without decoding.
    nonisolated static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    nonisolated static func hash(of content: CapturedContent) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(content.kind.rawValue.utf8))
        hasher.update(data: content.data)
        if let plain = content.plain { hasher.update(data: Data(plain.utf8)) }
        // Not the extras: apps put volatile ids in their HTML, which would defeat dedupe.
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The extras blob (binary property list), nil when there are none. Pure; `prepare()`
    /// calls it off the main actor.
    nonisolated static func encodeExtras(_ extras: [PasteboardRepresentation]) -> Data? {
        guard !extras.isEmpty else { return nil }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(extras)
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
