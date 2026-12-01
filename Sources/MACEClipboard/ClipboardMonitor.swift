import AppKit
import MACECore

/// Watches the pasteboard change count and records new items. Read-only: it never writes the
/// pasteboard. The only timer in the feature lives here.
@MainActor final class ClipboardMonitor {
    private let pasteboard: any PasteboardAccess
    private let store: ClipboardStore
    private let pasteboardGuard: PasteboardGuard
    private let power: any PowerStateProviding
    private let excludedBundleIDs: () -> [String]
    private let frontmostApp: () -> SourceApp?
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
         frontmostApp: @escaping () -> SourceApp?, log: Log) {
        self.pasteboard = pasteboard
        self.store = store
        self.pasteboardGuard = pasteboardGuard
        self.power = power
        self.excludedBundleIDs = excludedBundleIDs
        self.frontmostApp = frontmostApp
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

    /// Picks the interval from the power state; stops the timer while the screen is locked or asleep.
    func reschedule() {
        invalidateTimer()
        guard isRunning, !power.isScreenAsleepOrLocked else { return }
        let interval = Self.interval(source: power.source, lowPower: power.isLowPowerMode)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        scheduledInterval = interval
        tick()   // catches a change that happened while the timer was stopped
    }

    private func invalidateTimer() {
        timer?.invalidate()
        timer = nil
        scheduledInterval = nil
    }

    // MARK: Polling

    /// Reads the integer change count; touches nothing else unless it changed.
    func tick() {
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
        guard let content = readContent(types: types) else { return }
        store.add(content, source: app)
    }

    /// First match wins: file URLs, image, rich text, plain string.
    func readContent(types: [String]) -> CapturedContent? {
        if types.contains(PasteboardTypes.fileURL) {
            let urls = pasteboard.fileURLs()
            if !urls.isEmpty { return Self.filesContent(urls) }
        }
        if types.contains(PasteboardTypes.png) || types.contains(PasteboardTypes.tiff) {
            if let content = imageContent(types: types) { return content }
        }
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

    private func imageContent(types: [String]) -> CapturedContent? {
        let png: Data?
        if let direct = pasteboard.data(for: PasteboardTypes.png) {
            png = direct
        } else if let tiff = pasteboard.data(for: PasteboardTypes.tiff) {
            guard tiff.count <= ClipboardLimits.maxImageBytes * 4 else { return nil }
            png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        } else {
            png = nil
        }
        guard let png, png.count <= ClipboardLimits.maxImageBytes else { return nil }
        var detail: String?
        if let rep = NSBitmapImageRep(data: png) { detail = "\(rep.pixelsWide)×\(rep.pixelsHigh)" }
        return CapturedContent(kind: .image, data: png, plain: nil, preview: "Image", detail: detail)
    }

    private static func plainText(fromRTF data: Data) -> String? {
        NSAttributedString(rtf: data, documentAttributes: nil)?.string
    }
}
