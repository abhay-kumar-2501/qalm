import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Built once for the suite (it takes a moment); the builder is pure.
private let index = EmojiIndex.build(regionName: { Locale(identifier: "en_US").localizedString(forRegionCode: $0) })

struct EmojiIndexTests {
    private func entry(_ symbol: String) -> EmojiEntry? { index.first { $0.symbol == symbol } }

    @Test func containsFire() throws {
        let fire = try #require(entry("\u{1F525}"))
        #expect(fire.name == "fire")
        #expect(fire.kind == .emoji)
        #expect(fire.displayName == "Fire")
    }

    @Test func containsFlagsNamedThroughLocale() throws {
        let germany = try #require(entry("\u{1F1E9}\u{1F1EA}"))
        #expect(germany.name == "flag germany")
        #expect(germany.kind == .flag)
        #expect(EmojiIndex.flag(for: "JP") == "\u{1F1EF}\u{1F1F5}")
        #expect(EmojiIndex.flag(for: "j1") == nil)
    }

    @Test func containsArrowsCurrencyMathBoxAndTechnical() throws {
        #expect(try #require(entry("→")).name == "rightwards arrow")
        #expect(try #require(entry("€")).name == "euro sign")
        #expect(try #require(entry("$")).name == "dollar sign")
        #expect(try #require(entry("≠")).name == "not equal to")
        #expect(try #require(entry("─")).name == "box drawings light horizontal")
        #expect(try #require(entry("⌘")).name == "place of interest sign")
        #expect(entry("€")?.kind == .symbol)
    }

    @Test func textDefaultEmojiGetThePresentationSelector() throws {
        let heart = try #require(entry("\u{2764}\u{FE0F}"))
        #expect(heart.name == "heavy black heart")
        #expect(entry("\u{2764}") == nil)   // not listed twice
    }

    @Test func leavesOutModifiersIndicatorsAndDigits() {
        #expect(entry("\u{1F3FB}") == nil)   // skin tone
        #expect(entry("\u{1F1E9}") == nil)   // lone regional indicator
        #expect(entry("1") == nil && entry("#") == nil)
        #expect(Set(index.map(\.symbol)).count == index.count)
    }

    @Test func sizeIsInTheExpectedRange() {
        #expect(index.count > 2_500)
        #expect(index.count < 6_000)
    }
}

struct EmojiSearchTests {
    private let entries = [
        EmojiEntry(symbol: "🔥", name: "fire", kind: .emoji),
        EmojiEntry(symbol: "🚒", name: "fire engine", kind: .emoji),
        EmojiEntry(symbol: "🧯", name: "fire extinguisher", kind: .emoji),
        EmojiEntry(symbol: "🎆", name: "fireworks", kind: .emoji),
        EmojiEntry(symbol: "🧨", name: "firecracker", kind: .emoji),
        EmojiEntry(symbol: "→", name: "rightwards arrow", kind: .symbol),
        EmojiEntry(symbol: "⇒", name: "rightwards double arrow", kind: .symbol),
        EmojiEntry(symbol: "➡️", name: "black rightwards arrow", kind: .emoji),
        EmojiEntry(symbol: "🇫🇷", name: "flag france", kind: .flag),
    ]

    @Test func exactBeatsWordBeatsPrefix() {
        let found = EmojiSearch.search("fire", in: entries, limit: 9).map(\.symbol)
        #expect(found.first == "🔥")
        #expect(Array(found.prefix(3)) == ["🔥", "🚒", "🧯"])   // whole word, shorter first
        #expect(Set(found.suffix(2)) == ["🎆", "🧨"])           // prefixes last
    }

    @Test func everyTermMustMatch() {
        #expect(EmojiSearch.search("fire eng", in: entries).map(\.symbol) == ["🚒"])
        #expect(EmojiSearch.search("arrow double", in: entries).map(\.symbol) == ["⇒"])
        #expect(EmojiSearch.search("zebra", in: entries).isEmpty)
        #expect(EmojiSearch.search("", in: entries).isEmpty)
    }

    @Test func emojiBeforeSymbolsOnEqualScores() {
        let found = EmojiSearch.search("rightwards arrow", in: entries).map(\.symbol)
        #expect(found.first == "→")   // exact name wins
        #expect(found.dropFirst().first == "➡️")   // then the emoji
    }

    @Test func recentsLeadAmongEquals() {
        let found = EmojiSearch.search("fire", in: entries, recents: ["🧯"]).map(\.symbol)
        #expect(found.prefix(3) == ["🔥", "🧯", "🚒"])
    }

    @Test func substringsNeedThreeLetters() {
        #expect(EmojiSearch.search("ran", in: entries).map(\.symbol) == ["🇫🇷"])
        #expect(EmojiSearch.search("ra", in: entries).isEmpty)
    }

    @Test func limit() {
        #expect(EmojiSearch.search("fire", in: entries, limit: 2).count == 2)
    }

    @Test(arguments: [(":fire", "fire"), (": fire ", "fire"), (":", ""), ("emoji fire", "fire"), ("Emoji  red heart", "red heart"),
                      ("emoji", "")])
    func queryText(text: String, expected: String) {
        #expect(EmojiSearch.queryText(text) == expected)
    }

    @Test func notEmojiQueries() {
        #expect(EmojiSearch.queryText("fire") == nil)
        #expect(EmojiSearch.queryText("emojis") == nil)
    }

    @Test func recentsOrderingAndCap() {
        var list: [String] = []
        for i in 0..<30 { list = Recents.adding("s\(i)", to: list) }
        #expect(list.count == 24)
        #expect(list.first == "s29")
        #expect(list.last == "s6")
        list = Recents.adding("s10", to: list)
        #expect(list.first == "s10")
        #expect(list.count == 24)
        #expect(list.filter { $0 == "s10" }.count == 1)
    }
}

private let smallIndex = [EmojiEntry(symbol: "🔥", name: "fire", kind: .emoji),
                          EmojiEntry(symbol: "→", name: "rightwards arrow", kind: .symbol)]

@MainActor struct EmojiProviderTests {

    private func provider(settings: FakeSettings, keys: MockKeystrokes, store: EmojiIndexStore? = nil,
                          pasteboardName: NSPasteboard.Name, pasteboardGuard: PasteboardGuard = PasteboardGuard()) -> EmojiProvider {
        EmojiProvider(store: store ?? EmojiIndexStore(builder: { smallIndex }), settings: settings,
                      pasteBack: testPasteBack(keys: keys, name: pasteboardName, guard: pasteboardGuard),
                      pasteboardGuard: pasteboardGuard, pasteboardName: pasteboardName, log: Log())
    }

    @Test func returnPastesAndRecordsARecent() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let settings = FakeSettings()
        let keys = MockKeystrokes()
        let host = MockHost()
        keys.hostVisibleAtPost = { host.isVisible }
        let pasteboardGuard = PasteboardGuard()
        let provider = provider(settings: settings, keys: keys, pasteboardName: name, pasteboardGuard: pasteboardGuard)
        let row = try #require(await collect(provider, ":fire").first?.first)
        #expect(row.title.hasPrefix("🔥"))
        #expect(row.secondary.map(\.title) == ["Copy", "Paste"])
        #expect(row.secondaryInfo.map(\.shortcut) == [["⌘", "↩"], ["⇧", "↩"]])
        #expect(row.secondaryInfo.last?.symbol == "doc.on.clipboard")
        #expect(row.resolvedGroup == .emoji)
        #expect(isDismiss(await row.action(command(":fire", host: host))))
        #expect(keys.posted == [.paste])
        #expect(keys.visibleWhenPosted == [false])   // the bar was hidden first
        let pasteboard = NSPasteboard(name: name)
        #expect(pasteboard.string(forType: .string) == "🔥")
        #expect(pasteboardGuard.isOwnWrite(changeCount: pasteboard.changeCount))
        #expect(settings.get(.launcherEmojiRecents) == ["🔥"])
    }

    @Test func commandReturnCopiesWithoutPasting() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let settings = FakeSettings()
        let keys = MockKeystrokes()
        let provider = provider(settings: settings, keys: keys, pasteboardName: name)
        let row = try #require(await collect(provider, "emoji arrow").first?.first)
        #expect(isDismiss(await row.secondary[0].action(command("emoji arrow"))))
        #expect(keys.posted.isEmpty)
        #expect(NSPasteboard(name: name).string(forType: .string) == "→")
        #expect(settings.get(.launcherEmojiRecents) == ["→"])
    }

    @Test func colonAloneListsRecents() async throws {
        let name = privatePasteboardName()
        let settings = FakeSettings()
        settings.set(.launcherEmojiRecents, ["→", "🔥", "gone"])
        let provider = provider(settings: settings, keys: MockKeystrokes(), pasteboardName: name)
        let rows = try #require(await collect(provider, ":").first)
        #expect(rows.map(\.title.first) == ["→", "🔥"])
        #expect(await collect(provider, "fire").isEmpty)
    }

    @Test func shiftReturnPastesLikeReturn() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let keys = MockKeystrokes()
        let provider = provider(settings: FakeSettings(), keys: keys, pasteboardName: name)
        let row = try #require(await collect(provider, ":fire").first?.first)
        let paste = try #require(row.secondaryInfo.firstIndex { $0.shortcut == ["⇧", "↩"] })
        #expect(isDismiss(await row.secondary[paste].action(command(":fire"))))
        #expect(keys.posted == [.paste])
    }

    @Test func theBarShowsUpToThirtyTwo() async throws {
        let many = (0..<40).map { EmojiEntry(symbol: "s\($0)", name: "fire \($0)", kind: .symbol) }
        let provider = provider(settings: FakeSettings(), keys: MockKeystrokes(),
                                store: EmojiIndexStore(builder: { many }), pasteboardName: privatePasteboardName())
        let rows = try #require(await collect(provider, ":fire").first)
        #expect(rows.count == EmojiProvider.barLimit)
        #expect(EmojiProvider.barLimit == 32)
    }

    @Test func pasteFailureStillLeavesTheSymbolCopied() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let keys = MockKeystrokes()
        keys.error = KeystrokeError.accessibilityNotGranted
        let provider = provider(settings: FakeSettings(), keys: keys, pasteboardName: name)
        let row = try #require(await collect(provider, ":fire").first?.first)
        _ = await row.action(command(":fire"))
        #expect(NSPasteboard(name: name).string(forType: .string) == "🔥")
    }

    @Test func theIndexIsBuiltOnceAndDroppedWithItsPressureSource() async {
        let counter = BuildCounter()
        let store = EmojiIndexStore(builder: { counter.increment(); return smallIndex })
        #expect(store.entries == nil)
        #expect(!store.hasPressureSource)
        async let a = store.load()
        async let b = store.load()
        _ = await (a, b)
        _ = await store.load()
        #expect(counter.value == 1)
        #expect(store.entries?.count == 2)
        #expect(store.hasPressureSource)
        store.drop()
        #expect(store.entries == nil)
        #expect(!store.hasPressureSource)
        _ = await store.load()
        #expect(counter.value == 2)
        store.drop()
    }
}

private final class BuildCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
