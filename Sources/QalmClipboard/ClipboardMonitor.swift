import AppKit
import QalmCore

/// Watches the pasteboard change count and records new items. Read-only: it never writes the
/// pasteboard. The only timer in the feature lives here.
///
/// The poll backs off while the user is idle (no keyboard or mouse input for `idleThreshold`):
/// a change count is never lost, only observed a little later, and nobody copies without input.
/// Reading the pasteboard stays on the main actor (it must); converting, measuring and hashing
/// the payload runs in `pipeline`, off the main actor in the app.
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
    /// Seconds since the last user input (a read-only query, not an event tap), nil if unknown.
    private let idleSeconds: () -> TimeInterval?
    private let pipeline: any CapturePipeline
    private let log: Log

    private var timer: Timer?
    private var powerToken: ObservationToken?
    private var lastChangeCount = 0
    private(set) var isRunning = false

    /// Seconds between change-count reads, or nil while the timer is stopped.
    private(set) var scheduledInterval: TimeInterval?
    var hasTimer: Bool { timer != nil }

    init(pasteboard: any PasteboardAccess, store: ClipboardStore, pasteboardGuard: PasteboardGuard,
         power: any PowerStateProviding, excludedBundleIDs: @escaping () -> [String],
         frontmostApp: @escaping () -> SourceApp?,
         idleSeconds: @escaping () -> TimeInterval?,
         pipeline: any CapturePipeline,
         log: Log) {
        self.pasteboard = pasteboard
        self.store = store
        self.pasteboardGuard = pasteboardGuard
        self.power = power
        self.excludedBundleIDs = excludedBundleIDs
        self.frontmostApp = frontmostApp
        self.idleSeconds = idleSeconds
        self.pipeline = pipeline
        self.log = log
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastChangeCount = pasteboard.changeCount
        powerToken = power.observe { [weak self] in self?.reschedule() }
        reschedule()
    }

    func stop() {
        isRunning = false
        powerToken?.cancel()
        powerToken = nil
        invalidateTimer()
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
        store.pruneExpired()   // on start, wake, unlock and power changes: the periodic age check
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
        let app = frontmostApp()
        if ClipboardFilter.isExcluded(bundleID: app?.bundleID, excluded: excludedBundleIDs()) { return }
        guard let raw = readRaw(types: types) else { return }
        let store = store
        pipeline.submit(raw) { prepared in
            store.add(prepared.content, source: app, hash: prepared.hash, screened: true)
        }
    }

    /// First match wins: file URLs, image, rich text, plain string. Images come back as raw
    /// bytes; `RawCapture.prepare` converts and measures them off the main actor.
    func readRaw(types: [String]) -> RawCapture? {
        if types.contains(PasteboardTypes.fileURL) {
            let urls = pasteboard.fileURLs()
            if !urls.isEmpty { return .content(Self.filesContent(urls)) }
        }
        if types.contains(PasteboardTypes.png) || types.contains(PasteboardTypes.tiff) {
            if let png = pasteboard.data(for: PasteboardTypes.png) {
                if png.count <= ClipboardLimits.maxImageBytes { return .png(png) }
            } else if let tiff = pasteboard.data(for: PasteboardTypes.tiff),
                      tiff.count <= ClipboardLimits.maxImageBytes * 4 {
                // If the TIFF turns out unusable, the text on the pasteboard is recorded instead.
                return .tiff(tiff, fallback: readText(types: types))
            }
        }
        return readText(types: types).map(RawCapture.content)
    }

    /// Text-only part of `readRaw`: rich text, then plain string.
    private func readText(types: [String]) -> CapturedContent? {
        if types.contains(PasteboardTypes.rtf), let rtf = pasteboard.data(for: PasteboardTypes.rtf) {
            let plain = pasteboard.string() ?? Self.plainText(fromRTF: rtf) ?? ""
            if rtf.count <= ClipboardLimits.maxTextBytes, plain.utf8.count <= ClipboardLimits.maxTextBytes,
               !plain.allSatisfy(\.isWhitespace) {
                return CapturedContent(kind: .richText, data: rtf, plain: plain,
                                       preview: plain.clipboardPreview, detail: nil)
            }
            return nil
        }
        if let text = pasteboard.string() {
            let data = Data(text.utf8)
            guard data.count <= ClipboardLimits.maxTextBytes, !text.allSatisfy(\.isWhitespace) else { return nil }
            return CapturedContent(kind: .text, data: data, plain: nil, preview: text.clipboardPreview, detail: nil)
        }
        return nil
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
