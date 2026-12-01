import AppKit
import QalmCore

/// One emoji or symbol.
struct EmojiEntry: Equatable, Sendable {
    enum Kind: Int, Sendable, Comparable {
        case emoji, flag, symbol
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    let symbol: String
    /// Lowercased Unicode name ("fire") or, for flags, "flag " plus the region name.
    let name: String
    let kind: Kind
    /// `name` split into words, for prefix matching.
    let words: [Substring]

    init(symbol: String, name: String, kind: Kind) {
        self.symbol = symbol
        self.name = name
        self.kind = kind
        self.words = name.split(whereSeparator: { $0 == " " || $0 == "-" })
    }

    /// "Fire", "Flag Germany".
    var displayName: String { name.capitalized }
}

/// Builds the index from Unicode itself (v2 10.16), no resource file.
enum EmojiIndex {
    /// Symbol blocks searched besides emoji: arrows, mathematical, currency, box drawing, technical.
    static let symbolRanges: [ClosedRange<UInt32>] = [
        0x20A0...0x20CF,   // Currency Symbols
        0x2190...0x21FF,   // Arrows
        0x2200...0x22FF,   // Mathematical Operators
        0x2300...0x23FF,   // Miscellaneous Technical
        0x2500...0x257F,   // Box Drawing
        0x27F0...0x27FF,   // Supplemental Arrows-A
        0x2900...0x297F,   // Supplemental Arrows-B
        0x2980...0x29FF,   // Miscellaneous Mathematical Symbols-B
        0x2A00...0x2AFF,   // Supplemental Mathematical Operators
        0x2B00...0x2BFF,   // Miscellaneous Symbols and Arrows
    ]
    static let emojiRanges: [ClosedRange<UInt32>] = [0x00A0...0x33FF, 0x1F000...0x1FAFF]

    static func build(regionName: (String) -> String? = { Locale.current.localizedString(forRegionCode: $0) }) -> [EmojiEntry] {
        var entries: [EmojiEntry] = []
        var seen = Set<String>()
        func add(_ symbol: String, _ name: String, _ kind: EmojiEntry.Kind) {
            guard seen.insert(symbol).inserted else { return }
            entries.append(EmojiEntry(symbol: symbol, name: name, kind: kind))
        }

        for range in emojiRanges {
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let p = scalar.properties
                guard p.isEmoji, !p.isEmojiModifier,
                      !(0x1F1E6...0x1F1FF).contains(value), let name = p.name else { continue }
                // Text-default emoji get the emoji presentation selector so they render as emoji.
                let symbol = p.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}"
                add(symbol, name.lowercased(), .emoji)
            }
        }
        // ASCII and Latin-1 currency signs ($ ¢ £ ¤ ¥) join the currency block.
        for value: UInt32 in [0x24, 0xA2, 0xA3, 0xA4, 0xA5] {
            if let scalar = Unicode.Scalar(value), let name = scalar.properties.name {
                add(String(scalar), name.lowercased(), .symbol)
            }
        }
        for range in symbolRanges {
            for value in range {
                guard let scalar = Unicode.Scalar(value), let name = scalar.properties.name,
                      scalar.properties.generalCategory != .unassigned,
                      !seen.contains(String(scalar) + "\u{FE0F}") else { continue }
                add(String(scalar), name.lowercased(), .symbol)
            }
        }
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isUppercase }),
                  let flag = flag(for: code), let regionText = regionName(code) else { continue }
            add(flag, "flag " + regionText.lowercased(), .flag)
        }
        return entries
    }

    /// "DE" → 🇩🇪 (two regional indicators).
    static func flag(for code: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for letter in code.unicodeScalars {
            guard letter.isASCII, ("A"..."Z").contains(Character(letter)),
                  let indicator = Unicode.Scalar(0x1F1E6 + letter.value - 65) else { return nil }
            scalars.append(indicator)
        }
        return String(scalars)
    }
}

/// Ranking for emoji search. Pure.
enum EmojiSearch {
    /// Every query word must start a word of the name (or, for words of 3+ letters, appear in it).
    /// Exact name first, then whole-word matches, then prefixes; emoji before flags before
    /// symbols; recents first among equals; shorter names first.
    static func search(_ query: String, in entries: [EmojiEntry], recents: [String] = [], limit: Int = 9) -> [EmojiEntry] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        let joined = terms.joined(separator: " ")
        let recentRank = Dictionary(recents.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var scored: [(entry: EmojiEntry, score: Int)] = []
        for entry in entries {
            var score = 0
            var matchedAll = true
            for term in terms {
                if entry.words.contains(where: { $0 == term }) {
                    score += 3
                } else if entry.words.contains(where: { $0.hasPrefix(term) }) {
                    score += 2
                } else if term.count >= 3, entry.name.contains(term) {
                    score += 1
                } else {
                    matchedAll = false
                    break
                }
            }
            guard matchedAll else { continue }
            if entry.name == joined { score += 10 }
            scored.append((entry, score))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.entry.kind != b.entry.kind { return a.entry.kind < b.entry.kind }
            let ra = recentRank[a.entry.symbol] ?? Int.max, rb = recentRank[b.entry.symbol] ?? Int.max
            if ra != rb { return ra < rb }
            if a.entry.name.count != b.entry.name.count { return a.entry.name.count < b.entry.name.count }
            return a.entry.name < b.entry.name
        }
        return scored.prefix(limit).map(\.entry)
    }

    /// The search text of an emoji query: `:fire` → "fire", `emoji fire` → "fire", `:` → "".
    /// nil when the text is not an emoji query.
    static func queryText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(":") { return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) }
        let lower = trimmed.lowercased()
        if lower == "emoji" { return "" }
        if lower.hasPrefix("emoji ") { return String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        return nil
    }
}

/// Recents lists (emoji, newest first, deduplicated, capped). Pure.
enum Recents {
    static let emojiCap = 24

    static func adding(_ value: String, to list: [String], cap: Int = emojiCap) -> [String] {
        Array(([value] + list.filter { $0 != value }).prefix(cap))
    }
}

/// Holds the index while it is in use: built off the main actor on first use, dropped on a
/// memory-pressure warning or `drop()`. The pressure source exists only while the index does.
@MainActor final class EmojiIndexStore {
    private(set) var entries: [EmojiEntry]?
    private var building: Task<[EmojiEntry], Never>?
    private var pressureSource: (any DispatchSourceMemoryPressure)?
    private let builder: @Sendable () -> [EmojiEntry]

    init(builder: @escaping @Sendable () -> [EmojiEntry] = { EmojiIndex.build() }) {
        self.builder = builder
    }

    var hasPressureSource: Bool { pressureSource != nil }

    func load() async -> [EmojiEntry] {
        if let entries { return entries }
        let task: Task<[EmojiEntry], Never>
        if let building {
            task = building
        } else {
            let builder = builder
            task = Task.detached(priority: .userInitiated) { builder() }
            building = task
        }
        let built = await task.value
        if building == task {
            building = nil
            entries = built
            installPressureSource()
        }
        return entries ?? built
    }

    func drop() {
        entries = nil
        building?.cancel()
        building = nil
        pressureSource?.cancel()
        pressureSource = nil
    }

    private func installPressureSource() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drop() }
        }
        source.resume()
        pressureSource = source
    }
}

/// `:fire` or `emoji fire`. Return pastes into the app that was frontmost; ⌘Return copies.
@MainActor final class EmojiProvider: CommandProvider {
    let id = "launcher.emoji"
    /// The command bar's emoji grid holds 8 × 4 (spec 3.7).
    static let barLimit = 32
    let feature = FeatureID.launcher
    private let store: EmojiIndexStore
    private let settings: any SettingsStoring
    private let keystrokes: any KeystrokePosting
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let log: Log
    private let pasteDelay: Duration

    init(store: EmojiIndexStore, settings: any SettingsStoring, keystrokes: any KeystrokePosting,
         pasteboardGuard: PasteboardGuard, pasteboardName: NSPasteboard.Name = .general, log: Log,
         pasteDelay: Duration = .milliseconds(80)) {
        self.store = store
        self.settings = settings
        self.keystrokes = keystrokes
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.log = log
        self.pasteDelay = pasteDelay
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        guard let term = EmojiSearch.queryText(query.text) else { return singleSnapshot([]) }
        return producedStream { [self] continuation in
            let entries = await store.load()
            guard !Task.isCancelled else { return }
            let recents = settings.get(.launcherEmojiRecents)
            let found: [EmojiEntry]
            if term.isEmpty {
                let bySymbol = Dictionary(entries.map { ($0.symbol, $0) }, uniquingKeysWith: { a, _ in a })
                found = recents.compactMap { bySymbol[$0] }.prefix(Self.barLimit).map { $0 }
            } else {
                found = EmojiSearch.search(term, in: entries, recents: recents, limit: Self.barLimit)
            }
            let items = found.enumerated().map { index, entry in item(entry, score: 0.99 - 0.001 * Double(index)) }
            if !items.isEmpty { continuation.yield(items) }
        }
    }

    private func item(_ entry: EmojiEntry, score: Double) -> CommandItem {
        let symbol = entry.symbol
        return CommandItem(
            id: "\(id):\(symbol)", title: "\(symbol)  \(entry.displayName)",
            subtitle: entry.kind == .symbol ? "Symbol · Return pastes, ⌘Return copies" : "Return pastes, ⌘Return copies",
            icon: .none, score: score,
            action: { [weak self] context in
                await self?.paste(symbol, context: context)
                return .dismiss
            },
            secondary: [
                ("Copy", { [weak self] _ in
                    self?.copy(symbol)
                    return .dismiss
                }),
                // Return already pastes; ⇧Return is the bar-wide paste key, so it pastes too.
                ("Paste", { [weak self] context in
                    await self?.paste(symbol, context: context)
                    return .dismiss
                }),
            ],
            group: .emoji,
            secondaryInfo: [CommandActionInfo(symbol: "doc.on.doc", shortcut: ["⌘", "↩"]), ResultPaster.info])
    }

    func copy(_ symbol: String) {
        Actions.copy(symbol, guard: pasteboardGuard, to: pasteboardName)
        settings.set(.launcherEmojiRecents, Recents.adding(symbol, to: settings.get(.launcherEmojiRecents)))
    }

    /// Copies, hides the bar, reactivates the target app and posts ⌘V. Without Accessibility the
    /// symbol stays on the pasteboard and a beep says the paste did not happen.
    func paste(_ symbol: String, context: CommandContext) async {
        copy(symbol)
        context.host.hide()
        if let target = context.targetApp, !target.isActive { target.activate() }
        try? await Task.sleep(for: pasteDelay)
        do {
            try keystrokes.post(.paste)
        } catch {
            log.error("Could not post the paste keystroke for an emoji", category: "launcher")
            NSSound.beep()
        }
    }

    func stop() { store.drop() }
}
