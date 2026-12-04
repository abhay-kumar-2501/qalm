import AppKit
import QalmCore

/// Watches the pasteboard change count and records new items. Read-only: it never writes the
/// pasteboard. The only timer in the feature lives here.
///
/// The poll backs off while the user is idle (no keyboard or mouse input for `idleThreshold`):
/// a change count is never lost, only observed a little later, and nobody copies without input.
/// Reading the pasteboard stays on the main actor (it must); converting, measuring and hashing
/// the payload runs in `pipeline`, off the main actor in the app.
///
/// Source app: the app that was in front when the change count moved, not when the poll ran.
/// Every app activation first checks the change count (one integer read) and charges any change
/// to the app that was in front until then, so a copy in an excluded app followed by a quick
/// switch is still dropped. While paused the timer is off and nothing is read.
@MainActor final class ClipboardMonitor {
    /// Seconds without input after which the poll slows to `idleInterval`.
    static let idleThreshold: TimeInterval = 30
    /// Poll interval while idle.
    static let idleInterval: TimeInterval = 3

    private let pasteboard: any PasteboardAccess
    private let store: ClipboardStore
    private let pasteboardGuard: PasteboardGuard
    private let power: any PowerStateProviding
    private let excludedBundleIDs: () -> [String]
    private let frontmostApp: () -> SourceApp?
    private let observeActivations: (@escaping @MainActor (SourceApp?) -> Void) -> ObservationToken
    /// Seconds since the last user input (a read-only query, not an event tap), nil if unknown.
    private let idleSeconds: () -> TimeInterval?
    private let pipeline: any CapturePipeline
    private let log: Log

    /// Called (on the main actor) when a copy is skipped because it is too large to keep. The panel
    /// turns the first one into a one-time note.
    var onTooLarge: (@MainActor () -> Void)?

    private var timer: Timer?
    private var powerToken: ObservationToken?
    private var activationToken: ObservationToken?
    private var lastChangeCount = 0
    private(set) var isRunning = false
    /// "Pause Clipboard History": no timer, no reads; copies made meanwhile are never recorded.
    private(set) var isPaused = false
    /// The app in front since the last activation event.
    private(set) var currentApp: SourceApp?

    /// Seconds between change-count reads, or nil while the timer is stopped.
    private(set) var scheduledInterval: TimeInterval?
    var hasTimer: Bool { timer != nil }

    init(pasteboard: any PasteboardAccess, store: ClipboardStore, pasteboardGuard: PasteboardGuard,
         power: any PowerStateProviding, excludedBundleIDs: @escaping () -> [String],
         frontmostApp: @escaping () -> SourceApp?,
         observeActivations: @escaping (@escaping @MainActor (SourceApp?) -> Void) -> ObservationToken = { _ in ObservationToken {} },
         idleSeconds: @escaping () -> TimeInterval?,
         pipeline: any CapturePipeline,
         log: Log) {
        self.pasteboard = pasteboard
        self.store = store
        self.pasteboardGuard = pasteboardGuard
        self.power = power
        self.excludedBundleIDs = excludedBundleIDs
        self.frontmostApp = frontmostApp
        self.observeActivations = observeActivations
        self.idleSeconds = idleSeconds
        self.pipeline = pipeline
        self.log = log
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastChangeCount = pasteboard.changeCount
        currentApp = frontmostApp()
        powerToken = power.observe { [weak self] in self?.reschedule() }
        activationToken = observeActivations { [weak self] app in self?.appDidActivate(app) }
        reschedule()
    }

    func stop() {
        isRunning = false
        powerToken?.cancel()
        powerToken = nil
        activationToken?.cancel()
        activationToken = nil
        invalidateTimer()
    }

    /// Another app came to the front. A change still unread happened while the previous app
    /// was in front, so it is read now and charged to that app; then the new app takes over.
    func appDidActivate(_ app: SourceApp?) {
        tick()
        currentApp = app
    }

    /// Pausing stops the timer. Resuming skips whatever was copied meanwhile.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            invalidateTimer()
        } else {
            lastChangeCount = pasteboard.changeCount
            reschedule()
        }
    }

    static func interval(source: PowerSource, lowPower: Bool) -> TimeInterval {
        if lowPower { return 2.0 }
        return source == .ac ? 0.5 : 1.0
    }

    /// The power-state interval, slowed to `idleInterval` once the user has been idle for
    /// `idleThreshold` seconds. Unknown idle time counts as active.
    static func interval(source: PowerSource, lowPower: Bool, idleSeconds: TimeInterval?) -> TimeInterval {
        let base = interval(source: source, lowPower: lowPower)
        guard let idleSeconds, idleSeconds >= idleThreshold else { return base }
        return max(base, idleInterval)
    }

    private var wantedInterval: TimeInterval {
        Self.interval(source: power.source, lowPower: power.isLowPowerMode, idleSeconds: idleSeconds())
    }

    /// Picks the interval from the power state; stops the timer while the screen is locked or asleep.
    func reschedule() {
        invalidateTimer()
        guard isRunning, !power.isScreenAsleepOrLocked else { return }
        store.pruneExpired()   // on start, wake, unlock and power changes: the periodic age check, paused or not
        guard !isPaused else { return }
        arm(wantedInterval)
        tick()   // catches a change that happened while the timer was stopped
    }

    private func arm(_ interval: TimeInterval) {
        ActiveTimers.invalidate(timer)
        timer = ActiveTimers.schedule(interval: interval, tolerance: interval * 0.2) { [weak self] in self?.tick() }
        scheduledInterval = interval
    }

    /// Re-arms the timer when the user went idle or came back. One clock read per tick.
    private func retimeIfNeeded() {
        guard let current = scheduledInterval else { return }
        let wanted = wantedInterval
        if wanted != current { arm(wanted) }
    }

    private func invalidateTimer() {
        ActiveTimers.invalidate(timer)
        timer = nil
        scheduledInterval = nil
    }

    // MARK: Polling

    /// Reads the integer change count; touches nothing else unless it changed.
    func tick() {
        guard !isPaused else { return }
        retimeIfNeeded()
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        capture(changeCount: count)
    }

    private func capture(changeCount: Int) {
        if pasteboardGuard.isOwnWrite(changeCount: changeCount) || pasteboardGuard.isRecordingSuspended { return }
        let types = pasteboard.types
        if ClipboardFilter.declaresBlockedType(types) { return }
        let app = currentApp
        if ClipboardFilter.isExcluded(bundleID: app?.bundleID, excluded: excludedBundleIDs()) { return }
        guard let raw = readRaw(types: types) else { return }
        if case .tooLarge = raw {
            onTooLarge?()
            return
        }
        let store = store
        pipeline.submit(raw) { prepared in
            store.add(prepared, source: app)
        }
    }

    /// File URLs first, then text (rich, then plain), then an image: text wins over a picture
    /// of it, as copied from Excel, Docs or a web page, except when the text is only the image's
    /// URL or alt text (a browser's Copy Image). A short allow list of other types comes along in
    /// `extras` so paste-back keeps the formatting. Images come back as raw bytes;
    /// `RawCapture.prepare` converts, measures, scans and encodes everything off the main actor.
    func readRaw(types: [String]) -> RawCapture? {
        if types.contains(PasteboardTypes.fileURL) {
            let urls = pasteboard.fileURLs()
            if !urls.isEmpty { return .content(Self.filesContent(urls)) }
        }
        var tooLarge = false
        var text: CapturedContent?
        switch readText(types: types) {
        case .content(let content): text = content
        case .tooLarge: tooLarge = true
        case .none: break
        }
        let imageType = ClipboardExtras.imageType(in: types)
        var extras = readFormatExtras(types: types)
        let html = extras.first { $0.type == ClipboardExtras.html }?.data
        if var text, imageType == nil || !ClipboardExtras.isImageCaption(text, html: html) {
            if let imageType, let image = readData(imageType, budget: Self.remainingBudget(extras)) {
                extras.append(PasteboardRepresentation(type: imageType, data: image))
            }
            text.extras = extras
            return .content(text)
        }
        // An image, with its caption kept as text for apps that only take text.
        if let text, text.kind == .text, text.data.count <= Self.remainingBudget(extras) {
            extras.append(PasteboardRepresentation(type: PasteboardTypes.string, data: text.data))
        }
        if let imageType, let data = pasteboard.data(for: imageType), !data.isEmpty {
            // Over the hard ceiling nothing is decoded or kept; anything smaller is shrunk to fit
            // off the main actor (`RawCapture.prepare`).
            if data.count > ClipboardLimits.maxImageInputBytes {
                tooLarge = true
            } else if imageType == PasteboardTypes.png {
                return .png(data, extras: extras)
            } else {
                return .tiff(data, fallback: text, extras: extras)
            }
        }
        if let text { return .content(text) }
        return tooLarge ? .tooLarge : nil
    }

    /// HTML, flat RTFD and web archive, in pasteboard order, within the per-item budget. Only
    /// these few formats are asked for, so the source app is not made to render every format
    /// it promised.
    func readFormatExtras(types: [String]) -> [PasteboardRepresentation] {
        var extras: [PasteboardRepresentation] = []
        for type in types where ClipboardExtras.formatTypes.contains(type) && !extras.contains(where: { $0.type == type }) {
            guard let data = readData(type, budget: Self.remainingBudget(extras)) else { continue }
            extras.append(PasteboardRepresentation(type: type, data: data))
        }
        return extras
    }

    private func readData(_ type: String, budget: Int) -> Data? {
        guard let data = pasteboard.data(for: type), !data.isEmpty, data.count <= budget else { return nil }
        return data
    }

    private static func remainingBudget(_ extras: [PasteboardRepresentation]) -> Int {
        ClipboardLimits.maxExtraBytes - extras.reduce(0) { $0 + $1.data.count }
    }

    /// What `readText` found.
    private enum TextRead {
        case content(CapturedContent)
        /// Text is there but over the size limit; nothing was turned into a String.
        case tooLarge
        case none
    }

    /// Text-only part of `readRaw`: rich text, then plain string. Sizes are checked on the raw
    /// bytes first, so a huge copy never becomes a String or an attributed string on the main actor.
    private func readText(types: [String]) -> TextRead {
        if types.contains(PasteboardTypes.rtf), let rtf = pasteboard.data(for: PasteboardTypes.rtf) {
            guard rtf.count <= ClipboardLimits.maxTextBytes else { return .tooLarge }
            let plainData = pasteboard.data(for: PasteboardTypes.string)
            if let plainData, plainData.count > ClipboardLimits.maxTextBytes { return .tooLarge }
            let plain = plainData.map { String(decoding: $0, as: UTF8.self) } ?? pasteboard.string()
                ?? Self.plainText(fromRTF: rtf) ?? ""
            if plain.utf8.count <= ClipboardLimits.maxTextBytes, !plain.allSatisfy(\.isWhitespace) {
                return .content(CapturedContent(kind: .richText, data: rtf, plain: plain,
                                                preview: plain.clipboardPreview, detail: nil))
            }
            return plain.utf8.count > ClipboardLimits.maxTextBytes ? .tooLarge : .none
        }
        if let data = pasteboard.data(for: PasteboardTypes.string) {
            guard data.count <= ClipboardLimits.maxTextBytes else { return .tooLarge }
            let text = String(decoding: data, as: UTF8.self)
            guard !text.allSatisfy(\.isWhitespace) else { return .none }
            return .content(CapturedContent(kind: .text, data: data, plain: nil, preview: text.clipboardPreview, detail: nil))
        }
        if let text = pasteboard.string() {
            let data = Data(text.utf8)
            guard data.count <= ClipboardLimits.maxTextBytes else { return .tooLarge }
            guard !text.allSatisfy(\.isWhitespace) else { return .none }
            return .content(CapturedContent(kind: .text, data: data, plain: nil, preview: text.clipboardPreview, detail: nil))
        }
        return .none
    }

    private static func filesContent(_ urls: [URL]) -> CapturedContent {
        let data = Data(urls.map(\.absoluteString).joined(separator: "\n").utf8)
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        let detail = urls.count == 1 ? "1 file" : "\(urls.count) files"
        return CapturedContent(kind: .files, data: data, plain: nil, preview: names.clipboardPreview, detail: detail)
    }

    private static func plainText(fromRTF data: Data) -> String? {
        NSAttributedString(rtf: data, documentAttributes: nil)?.string
    }
}

/// Which pasteboard types travel with an item besides its primary one: a short allow list.
enum ClipboardExtras {
    static let html = "public.html"
    /// Formatting other apps read back. Not PDF (large, and not text the secret scan can read).
    static let formatTypes: [String] = [html, "com.apple.flat-rtfd", "com.apple.webarchive"]

    /// At most one image: PNG, else TIFF, JPEG or HEIC (photos and files copied from Photos or
    /// Preview). Everything but PNG is converted to PNG when the item is stored.
    static func imageType(in types: [String]) -> String? {
        [PasteboardTypes.png, PasteboardTypes.tiff, PasteboardTypes.jpeg, PasteboardTypes.heic]
            .first { types.contains($0) }
    }

    /// True when plain text next to an image is only that image's URL or alt text (a browser's
    /// Copy Image), so the image is the item. Rich text and multi-line text never are.
    static func isImageCaption(_ text: CapturedContent, html: Data?) -> Bool {
        guard text.kind == .text else { return false }
        let string = String(decoding: text.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty, !string.contains(where: \.isNewline) else { return false }
        if !string.contains(where: \.isWhitespace), let scheme = URL(string: string)?.scheme?.lowercased(),
           ["http", "https", "file", "data"].contains(scheme) {
            return true
        }
        guard let html else { return false }
        let markup = String(decoding: html, as: UTF8.self)
        guard markup.range(of: "<img", options: .caseInsensitive) != nil else { return false }
        let visible = markup.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty || visible == string
    }
}
