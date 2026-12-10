import AppKit
import ImageIO
import Observation
import QalmCore
import SwiftUI

/// What the panel asks its controller to do. Every pasteboard write goes through the
/// controller, which marks it as qalm's own write.
struct ClipboardPanelHandlers {
    var close: @MainActor () -> Void = {}
    /// Writes text and pastes it into the target app without storing a new item.
    var pasteText: @MainActor (String) -> Void = { _ in }
    /// Writes content to the pasteboard (not stored); the panel stays open.
    var copy: @MainActor (PasteContent, String) -> Void = { _, _ in }
    var open: @MainActor (URL) -> Void = { _ in }
    var reveal: @MainActor ([URL]) -> Void = { _ in }
    var saveImage: @MainActor (ClipboardItem) -> Void = { _ in }
    var textFromImage: @MainActor (ClipboardItem) -> Void = { _ in }
    var clearHistory: @MainActor () -> Void = {}
    var openSettings: @MainActor () -> Void = {}
    /// Pauses or resumes recording (the feature setting and the monitor).
    var setPaused: @MainActor (Bool) -> Void = { _ in }
}

/// A file of a files item, as the preview shows it.
struct ClipboardFileEntry: Equatable, Sendable, Identifiable {
    var url: URL
    var size: Int64?
    var exists: Bool
    var isDirectory: Bool
    var id: URL { url }
}

/// Characters, words and lines of a text item.
struct ClipboardTextStats: Equatable, Sendable {
    var characters: Int
    var words: Int
    var lines: Int
}

/// Code as drawn: display text (pretty JSON, capped lines), line count and the tinted string.
struct PreparedCode: Sendable {
    var text: String
    var lineCount: Int
    /// Nil when the code is too long to tint.
    var tinted: AttributedString?
}

/// The loaded payload of the selected item (design spec 6.2 previews). Built off the main
/// actor, including everything a preview would otherwise compute while drawing (the RTF
/// parse, the stats, pretty JSON and tinting), so arrowing through large items stays smooth.
/// The panel keeps the last eight (LRU) within `ClipboardPanelModel.detailCacheBudget` and
/// drops them on close.
struct ClipboardDetail: Sendable {
    var id: UUID
    var text: String?
    var rtf: Data?
    var image: CGImage?
    var files: [ClipboardFileEntry] = []
    /// The rich text, clipped to `TextPreview.limit` characters.
    var attributed: AttributedString?
    /// The first `TextPreview.limit` characters of `text`, and whether there is more.
    var visibleText: String?
    var isTruncated = false
    var stats: ClipboardTextStats?
    var code: PreparedCode?

    /// Rough bytes held, for the cache budget: text counted twice (string plus derived forms).
    var estimatedBytes: Int {
        var bytes = (text?.utf8.count ?? 0) + (rtf?.count ?? 0) + (visibleText?.utf8.count ?? 0)
        if attributed != nil { bytes += (visibleText ?? text)?.utf8.count ?? 0 }
        if let code { bytes += code.text.utf8.count * (code.tinted == nil ? 1 : 2) }
        if let image { bytes += image.bytesPerRow * image.height }
        return bytes + files.count * 256
    }
}

/// Title, subtitle and icon of a link from `LPMetadataProvider` (opt-in).
struct LinkInfo: Equatable, Sendable {
    var title: String?
    var icon: CGImage?

    static func == (lhs: LinkInfo, rhs: LinkInfo) -> Bool { lhs.title == rhs.title && lhs.icon === rhs.icon }
}

/// State of one opening of the history panel. Created on show, dropped on close; everything
/// it caches (thumbnails, previews, link metadata) goes with it.
@MainActor @Observable final class ClipboardPanelModel {
    let store: ClipboardStore
    var query = "" { didSet { if query != oldValue { refresh(resetSelection: true) } } }
    var chip: ClipboardChip = .all { didSet { if chip != oldValue { refresh(resetSelection: true) } } }
    private(set) var rows: [ClipboardItem] = []
    private(set) var sections: [SelectionListSection<ClipboardItem>] = []
    var selectedID: UUID? { didSet { if selectedID != oldValue { selectionChanged() } } }
    /// A toast or message on the left of the action bar.
    var status: String?
    /// ⌘ is held: rows show ⌘1…⌘9.
    var showsBadges = false
    private(set) var isEditing = false
    var editText = ""
    private(set) var isZoomed = false
    /// Rich text shown as plain.
    var showsPlainRichText = false
    /// "Show all" pressed for the long text of this item.
    var expandedTextID: UUID?

    let actions = ActionPanelModel()
    let undo: ClipboardUndo

    private(set) var detail: ClipboardDetail?
    private(set) var thumbnails: [UUID: CGImage] = [:]
    private(set) var linkInfo: [String: LinkInfo] = [:]

    @ObservationIgnored var onChoose: ((ClipboardItem, PanelKey) -> Void)?
    @ObservationIgnored var handlers = ClipboardPanelHandlers()
    @ObservationIgnored var linkIconsEnabled: () -> Bool = { false }
    /// Recording is paused; the search zone button and the footer say so.
    var isPaused = false
    /// The user's additions; the built-in password managers are added when shown.
    @ObservationIgnored var excludedBundleIDs: () -> [String] = { [] }
    /// Fetches link metadata; replaced in tests. Only called when link icons are on.
    @ObservationIgnored var fetchLinkInfo: @MainActor (URL) async -> LinkInfo? = { await LinkMetadataFetcher.fetch($0) }
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored let calendar: Calendar

    @ObservationIgnored private var detailCache: [UUID: ClipboardDetail] = [:]
    @ObservationIgnored private var detailOrder: [UUID] = []
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var backfillTask: Task<Void, Never>?
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailOrder: [UUID] = []
    @ObservationIgnored private var thumbnailsLoading: Set<UUID> = []
    @ObservationIgnored private var observingStore = false

    static let detailCacheSize = 8
    /// Memory cap of the detail cache (the newest entry is always kept).
    static let defaultDetailCacheBudget = 24 * 1024 * 1024
    @ObservationIgnored var detailCacheBudget = ClipboardPanelModel.defaultDetailCacheBudget
    static let thumbnailCacheSize = 64
    static let linkDwell: Duration = .milliseconds(400)

    init(store: ClipboardStore, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.now = now
        self.calendar = calendar
        self.undo = ClipboardUndo(store: store)
        refresh(resetSelection: true)
        observingStore = true
        observeStore()
    }

    /// Re-ranks when the history changes while the panel is open (a copy made meanwhile, an
    /// item moved to the top, search prefixes finished loading). Event-driven: one observation,
    /// re-armed after each change, ended by `tearDown()`.
    private func observeStore() {
        guard observingStore else { return }
        withObservationTracking {
            _ = store.items
            _ = store.searchRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observingStore else { return }
                self.refresh()
                self.observeStore()
            }
        }
    }

    // MARK: Rows and selection

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Rows in the order they are drawn (sections flattened).
    var visibleRows: [ClipboardItem] { sections.flatMap(\.items) }

    var selectedItem: ClipboardItem? { rows.first { $0.id == selectedID } }

    func refresh(resetSelection: Bool = false) {
        let store = store
        rows = ClipboardSearch.rank(store.items, query: query, chip: chip, fullText: { store.searchPrefix(for: $0) })
        sections = ClipboardSections.sections(for: rows, isSearching: isSearching, now: now(), calendar: calendar)
        if !resetSelection, let selectedID, rows.contains(where: { $0.id == selectedID }) { return }
        selectedID = isSearching ? visibleRows.first?.id : Self.initialSelection(visibleRows, now: now(), calendar: calendar)
    }

    /// The first unpinned item copied today (the thing just copied), else the first unpinned
    /// item, else the first row (design spec 6.3).
    static func initialSelection(_ rows: [ClipboardItem], now: Date, calendar: Calendar) -> UUID? {
        rows.first { !$0.isPinned && calendar.isDate($0.date, inSameDayAs: now) }?.id
            ?? rows.first { !$0.isPinned }?.id
            ?? rows.first?.id
    }

    func move(_ delta: Int) {
        let list = visibleRows
        guard !list.isEmpty else { return }
        let current = list.firstIndex { $0.id == selectedID } ?? 0
        selectedID = list[min(max(current + delta, 0), list.count - 1)].id
    }

    /// ⌥↓ goes to the first row of the next section; ⌥↑ to the first row of this section, or
    /// of the previous one when already there.
    func moveSection(_ delta: Int) {
        guard !sections.isEmpty else { return }
        let current = sections.firstIndex { $0.items.contains { $0.id == selectedID } } ?? 0
        if delta < 0, sections[current].items.first?.id != selectedID {
            selectedID = sections[current].items.first?.id
            return
        }
        let target = min(max(current + delta, 0), sections.count - 1)
        selectedID = sections[target].items.first?.id
    }

    private func selectionChanged() {
        isEditing = false
        isZoomed = false
        detail = selectedID.flatMap { detailCache[$0] }
        loadDetail()
    }

    // MARK: Keys

    var keyContext: ClipboardKeyContext {
        ClipboardKeyContext(editing: isEditing, actionsOpen: actions.isOpen, hasQuery: !query.isEmpty)
    }

    /// The pause button in the search zone.
    func togglePause() {
        isPaused.toggle()
        handlers.setPaused(isPaused)
    }

    func handle(_ key: PanelKey) {
        if actions.isOpen {
            handleActionPanel(key)
            return
        }
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .previousSection: moveSection(-1)
        case .nextSection: moveSection(1)
        case .paste, .pastePlain, .copyOnly:
            if let item = selectedItem { onChoose?(item, key) }
        case .quickPaste(let n):
            let list = visibleRows
            guard list.indices.contains(n - 1) else { return }
            selectedID = list[n - 1].id
            onChoose?(list[n - 1], .paste)
        case .togglePin:
            guard let item = selectedItem else { return }
            if !store.setPinned(id: item.id, !item.isPinned) {
                flash(store.pinnedCount >= store.limits.maxPinned
                      ? "You can pin up to \(store.limits.maxPinned) items."
                      : "Pinned items are using all their space. Unpin something first.")
            } else {
                Haptics.tick(.generic)
            }
            refresh()
        case .delete:
            deleteSelected()
        case .undo:
            if let item = undo.undo() {
                refresh()
                selectedID = item.id
                status = nil
            }
        case .actions:
            openActions()
        case .nextChip: chip = chip.step(1)
        case .previousChip: chip = chip.step(-1)
        case .zoom:
            if selectedItem?.kind == .image { isZoomed.toggle() }
        case .edit:
            toggleEditing()
        case .open: run(.open)
        case .reveal: run(.reveal)
        case .copyColorFormat(let n):
            guard selectedItem?.resolvedFlavor == .color, ColorFormat.allCases.indices.contains(n - 1) else { return }
            run(.copyColor(ColorFormat.allCases[n - 1]))
        case .escape:
            escape()
        case .pasteEdited:
            guard isEditing else { return }
            handlers.pasteText(editText)
        case .actionType, .actionBackspace, .ignore:
            break
        }
    }

    private func handleActionPanel(_ key: PanelKey) {
        switch key {
        case .up: actions.move(-1)
        case .down: actions.move(1)
        case .paste: actions.runSelected()
        case .escape, .actions: actions.close()
        case .actionType(let text): actions.type(text)
        case .actionBackspace: actions.backspace()
        default: break
        }
    }

    /// Leave zoom or edit › clear the field › close (design spec 6.4).
    func escape() {
        if isZoomed { isZoomed = false; return }
        if isEditing { isEditing = false; return }
        if !query.isEmpty { query = ""; return }
        handlers.close()
    }

    var canEdit: Bool { selectedItem.map { $0.kind == .text || $0.kind == .richText } ?? false }

    func toggleEditing() {
        if isEditing { isEditing = false; return }
        guard canEdit, let item = selectedItem else { return }
        editText = store.plainText(for: item) ?? item.preview
        isEditing = true
    }

    func deleteSelected() {
        guard let item = selectedItem else { return }
        let index = visibleRows.firstIndex { $0.id == item.id } ?? 0
        undo.delete(id: item.id)
        refresh()
        let list = visibleRows
        if !list.isEmpty { selectedID = list[min(index, list.count - 1)].id }
        status = nil
    }

    func clearHistory() {
        store.clearUnpinned()
        refresh()
    }

    /// The left of the action bar: a message, the undo toast, or the counts.
    var footerText: String {
        ClipboardPanelText.context(status: status ?? (undo.pending != nil ? ClipboardUndo.toastText : nil)
                                       ?? (isPaused ? ClipboardPanelText.pausedText : nil),
                                   items: store.items.count, pinned: store.pinnedCount)
    }

    /// Shows a message for the toast duration.
    func flash(_ message: String, duration: Duration = NativeMotion.toastDuration) {
        status = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.status == message else { return }
            self?.status = nil
        }
    }

    // MARK: Actions (⌘K)

    func openActions() {
        let entries = ClipboardActions.descriptors(for: selectedItem, isJSON: selectedIsJSON).map { d in
            ActionPanelEntry(id: "\(d.id)", title: d.title, symbol: d.symbol, shortcut: d.shortcut, role: d.role) { [weak self] in
                self?.run(d.id)
            }
        }
        actions.open(entries, footnote: ClipboardPanelText.privacyFootnote(
            excluded: ClipboardFilter.allExcluded(user: excludedBundleIDs())))
    }

    var selectedIsJSON: Bool { selectedItem?.language == "json" }

    func run(_ id: ClipboardActions.ID) {
        let item = selectedItem
        switch id {
        case .paste: if let item { onChoose?(item, .paste) }
        case .pastePlain: if let item { onChoose?(item, .pastePlain) }
        case .copy: if let item { onChoose?(item, .copyOnly) }
        case .togglePin: handle(.togglePin)
        case .delete: deleteSelected()
        case .edit: toggleEditing()
        case .zoom: handle(.zoom)
        case .editExclusions: handlers.openSettings()
        case .clearHistory: handlers.clearHistory()
        case .copyColor(let format):
            guard let item, let color = ColorParsing.parse(fullText(of: item)) else { return }
            handlers.copy(.text(format.string(for: color)), "Copied \(format.title)")
        case .open:
            guard let item else { return }
            if let url = openURL(for: item) { handlers.open(url) } else { flash("Nothing to open.") }
        case .reveal:
            guard let item else { return }
            let urls = fileURLs(for: item)
            if urls.isEmpty { flash("Nothing to reveal.") } else { handlers.reveal(urls) }
        case .compose, .call:
            if let item, let url = openURL(for: item) { handlers.open(url) }
        case .copyValue:
            if let item { handlers.copy(.text(fullText(of: item)), "Copied") }
        case .copyMarkdownLink:
            guard let item else { return }
            let title = linkInfo[item.preview]?.title
            handlers.copy(.text(ClipboardActions.markdownLink(url: fullText(of: item), title: title)), "Copied Markdown link")
        case .copyHost:
            guard let item, let host = URL(string: fullText(of: item))?.host else { return }
            handlers.copy(.text(host), "Copied \(host)")
        case .copyMinified, .copyPretty:
            guard let item, let text = store.plainText(for: item),
                  let json = ClipboardActions.json(text, pretty: id == .copyPretty) else { return }
            handlers.copy(.text(json), id == .copyPretty ? "Copied pretty JSON" : "Copied minified JSON")
        case .pasteOneLine:
            guard let item, let text = store.plainText(for: item) else { return }
            handlers.pasteText(ClipboardActions.oneLine(text))
        case .copyPaths:
            guard let item else { return }
            handlers.copy(.text(fileURLs(for: item).map(\.path).joined(separator: "\n")), "Copied paths")
        case .copyImageAsFile:
            guard let item, let url = store.temporaryImageFile(for: item) else {
                flash("That image could not be copied as a file.")
                return
            }
            handlers.copy(.files([url]), "Copied as a file")
        case .saveImage:
            if let item { handlers.saveImage(item) }
        case .textFromImage:
            if let item { handlers.textFromImage(item) }
        }
    }

    /// The item's whole text, trimmed. The preview is cut at 200 characters and folds runs of
    /// spaces, so a long link opened or copied from it would be cut short.
    func fullText(of item: ClipboardItem) -> String {
        (store.plainText(for: item) ?? item.preview).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func openURL(for item: ClipboardItem) -> URL? {
        switch item.resolvedFlavor {
        case .files: return store.fileURLs(for: item).first
        case .link, .email, .phone, .path: break
        default: return nil
        }
        let text = fullText(of: item)
        switch item.resolvedFlavor {
        case .link: return URL(string: text)
        case .email: return URL(string: text.lowercased().hasPrefix("mailto:") ? text : "mailto:\(text)")
        case .phone: return URL(string: "tel:\(text.filter { $0.isNumber || $0 == "+" })")
        case .path: return URL(fileURLWithPath: ClipboardClassifier.expandedPath(text))
        default: return nil
        }
    }

    func fileURLs(for item: ClipboardItem) -> [URL] {
        switch item.resolvedFlavor {
        case .files: return store.fileURLs(for: item)
        case .path: return [URL(fileURLWithPath: ClipboardClassifier.expandedPath(fullText(of: item)))]
        default: return []
        }
    }

    // MARK: Loading (owned by this panel session)

    /// Called once the panel is on screen: classifies items stored before flavours existed,
    /// in small chunks, and writes the index once.
    func startBackfill() {
        guard backfillTask == nil, !store.unclassifiedIDs.isEmpty else { return }
        backfillTask = Task { @MainActor [weak self] in
            guard let ids = self?.store.unclassifiedIDs else { return }
            for (offset, id) in ids.enumerated() {
                guard !Task.isCancelled, let self else { return }
                self.store.classifyIfNeeded(id: id)
                if offset % 20 == 19 { await Task.yield() }
            }
            guard !Task.isCancelled, let self else { return }
            self.store.flushPendingIndexWrite()
            self.refresh()
            self.backfillTask = nil
        }
    }

    /// Loads the selected item's preview payload off the main actor; cancelled when the
    /// selection moves.
    func loadDetail() {
        detailTask?.cancel()
        linkTask?.cancel()
        guard var item = selectedItem else { detail = nil; return }
        if item.flavor == nil, store.classifyIfNeeded(id: item.id) != nil {
            refresh()
            item = selectedItem ?? item
        }
        if let cached = detailCache[item.id] {
            detail = cached
        } else {
            let request = ClipboardDetailLoader.Request(item: item, blob: store.blobURL(for: item),
                                                        plainBlob: store.plainBlobURL(for: item),
                                                        fileURLs: store.fileURLs(for: item))
            detailTask = Task { @MainActor [weak self] in
                let loaded = await ClipboardDetailLoader.load(request)
                guard !Task.isCancelled, let self else { return }
                self.cacheDetail(loaded)
                if self.selectedID == loaded.id { self.detail = loaded }
            }
        }
        scheduleLinkInfo(for: item)
    }

    /// Loads the selected item's payload on the calling thread (offscreen renders, tests).
    func loadDetailSynchronously() {
        guard let item = selectedItem else { return }
        let loaded = ClipboardDetailLoader.loadNow(.init(item: item, blob: store.blobURL(for: item),
                                                         plainBlob: store.plainBlobURL(for: item),
                                                         fileURLs: store.fileURLs(for: item)))
        cacheDetail(loaded)
        detail = loaded
    }

    /// Puts link metadata in this session's cache (tests and renders).
    func setLinkInfo(_ info: LinkInfo, for link: String) { linkInfo[link] = info }

    /// Puts a row thumbnail in this session's cache (renders).
    func setThumbnail(_ image: CGImage, for id: UUID) { thumbnails[id] = image }

    func setZoomed(_ zoomed: Bool) { isZoomed = zoomed && selectedItem?.kind == .image }

    private func cacheDetail(_ detail: ClipboardDetail) {
        detailCache[detail.id] = detail
        detailOrder.removeAll { $0 == detail.id }
        detailOrder.append(detail.id)
        while detailOrder.count > Self.detailCacheSize
                || (detailOrder.count > 1 && detailCacheBytes > detailCacheBudget) {
            detailCache.removeValue(forKey: detailOrder.removeFirst())
        }
    }

    /// Entries and estimated bytes in the detail cache (the budget test reads them).
    var detailCacheCount: Int { detailCache.count }
    var detailCacheBytes: Int { detailCache.values.reduce(0) { $0 + $1.estimatedBytes } }

    /// Link icons (opt-in): fetched only after the row has been selected for 400 ms, cached for
    /// this panel session only.
    private func scheduleLinkInfo(for item: ClipboardItem) {
        guard item.resolvedFlavor == .link, linkIconsEnabled(), linkInfo[item.preview] == nil,
              let url = URL(string: fullText(of: item)), url.scheme?.hasPrefix("http") == true else { return }
        let key = item.preview
        linkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.linkDwell)
            guard !Task.isCancelled, let self, self.selectedID == item.id else { return }
            guard let info = await self.fetchLinkInfo(url), !Task.isCancelled else { return }
            self.linkInfo[key] = info
        }
    }

    /// Row tiles of images: a 64 px thumbnail decoded off the main actor.
    func loadThumbnail(for item: ClipboardItem) async {
        guard item.kind == .image, thumbnails[item.id] == nil, !thumbnailsLoading.contains(item.id) else { return }
        thumbnailsLoading.insert(item.id)
        defer { thumbnailsLoading.remove(item.id) }
        let url = store.blobURL(for: item)
        let image = await Task.detached(priority: .userInitiated) { ClipboardDetailLoader.thumbnail(at: url, maxPixels: 64) }.value
        guard let image else { return }
        thumbnails[item.id] = image
        thumbnailOrder.append(item.id)
        while thumbnailOrder.count > Self.thumbnailCacheSize { thumbnails.removeValue(forKey: thumbnailOrder.removeFirst()) }
    }

    /// Everything this session holds goes: the pending delete is made final, lazily
    /// classified items are written, caches and tasks are dropped.
    func tearDown() {
        observingStore = false
        actions.close()
        undo.finalize()
        store.flushPendingIndexWrite()
        for task in [detailTask, toastTask, backfillTask, linkTask] { task?.cancel() }
        detailTask = nil
        toastTask = nil
        backfillTask = nil
        linkTask = nil
        detailCache.removeAll()
        detailOrder.removeAll()
        thumbnails.removeAll()
        thumbnailOrder.removeAll()
        linkInfo.removeAll()
        detail = nil
    }
}

/// Reads blobs and decodes images off the main actor.
enum ClipboardDetailLoader {
    struct Request: Sendable {
        var item: ClipboardItem
        var blob: URL
        var plainBlob: URL?
        var fileURLs: [URL]
    }

    static let previewPixels = 960

    static func load(_ request: Request) async -> ClipboardDetail {
        await Task.detached(priority: .userInitiated) { loadNow(request) }.value
    }

    static func loadNow(_ request: Request) -> ClipboardDetail {
        var detail = ClipboardDetail(id: request.item.id)
        switch request.item.kind {
        case .text:
            detail.text = (try? Data(contentsOf: request.blob)).flatMap { String(data: $0, encoding: .utf8) }
        case .richText:
            detail.rtf = try? Data(contentsOf: request.blob)
            detail.text = request.plainBlob.flatMap { try? Data(contentsOf: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        case .image:
            detail.image = thumbnail(at: request.blob, maxPixels: previewPixels)
        case .files:
            detail.files = request.fileURLs.map(fileEntry)
        }
        if request.item.flavor == .path {
            detail.files = [fileEntry(URL(fileURLWithPath: ClipboardClassifier.expandedPath(request.item.preview)))]
        }
        prepareText(&detail, flavor: request.item.resolvedFlavor, language: request.item.language)
        return detail
    }

    /// The work previews and the metadata grid would otherwise redo on every render.
    static func prepareText(_ detail: inout ClipboardDetail, flavor: ClipboardFlavor, language: String?) {
        if let rtf = detail.rtf { detail.attributed = RichTextPreview.attributed(rtf) }
        guard let text = detail.text else { return }
        let visible = TextPreview.visible(text, expanded: false)
        detail.visibleText = visible.truncated ? visible.text : nil
        detail.isTruncated = visible.truncated
        if [.text, .richText, .code].contains(flavor) {
            let s = ClipboardPanelText.stats(text)
            detail.stats = ClipboardTextStats(characters: s.characters, words: s.words, lines: s.lines)
        }
        if flavor == .code { detail.code = CodePreview.prepare(text, language: language) }
    }

    static func fileEntry(_ url: URL) -> ClipboardFileEntry {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let size = exists && !isDirectory.boolValue
            ? (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil : nil
        return ClipboardFileEntry(url: url, size: size, exists: exists, isDirectory: isDirectory.boolValue)
    }

    /// A downsampled image: never decodes the full bitmap.
    static func thumbnail(at url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
