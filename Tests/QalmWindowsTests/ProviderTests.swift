import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@MainActor final class FakePerformer: WindowCommandPerforming {
    private(set) var commands: [(command: WindowCommand, pid: pid_t?)] = []
    private(set) var applied: [String] = []
    private(set) var saveRequests = 0
    func performWindowCommand(_ command: WindowCommand, targetPID: pid_t?) { commands.append((command, targetPID)) }
    func applyLayout(named name: String) { applied.append(name) }
    func saveLayoutInteractively() async { saveRequests += 1 }
}

@MainActor @Suite struct WindowCommandsProviderTests {
    let hotkeys = FakeHotkeys()
    let performer = FakePerformer()
    let directory = temporaryDirectory()
    let store: WindowLayoutStore
    let provider: WindowCommandsProvider

    init() {
        store = WindowLayoutStore(directory: directory)
        provider = WindowCommandsProvider(hotkeys: hotkeys, store: store, performer: performer)
    }

    func results(_ text: String) async -> [CommandItem] {
        var last: [CommandItem] = []
        for await snapshot in provider.results(for: CommandQuery(text: text, sequence: 1)) { last = snapshot }
        return last
    }

    func context(_ app: NSRunningApplication?) -> CommandContext {
        CommandContext(query: CommandQuery(text: "", sequence: 1), host: FakeCommandBar(), targetApp: app)
    }

    @Test func identity() {
        #expect(provider.id == "windows.commands")
        #expect(provider.feature == .windows)
    }

    @Test func nothingForTheEmptyQuery() async {
        #expect(await results("").isEmpty)
        #expect(await results("   ").isEmpty)
    }

    @Test func oneRowPerSnapActionPlusRestoreAndSave() {
        // The empty-match path: query "w" matches every "Window: ..." row.
        let items = provider.items(matching: "window")
        let ids = Set(items.map(\.id))
        for action in SnapAction.allCases { #expect(ids.contains("windows.commands:\(action.rawValue)"), "\(action)") }
        #expect(ids.contains("windows.commands:restore"))
        let titles = Set(items.map(\.title))
        #expect(titles.contains("Window: Top Left Quarter"))
        #expect(titles.contains("Window: Move to Next Display"))
        #expect(titles.contains("Window: Restore"))
        #expect(items.filter { $0.id.hasPrefix("windows.commands:") }.count == Set(items.map(\.id)).count)
    }

    @Test func titlesAreWindowColonActionTitle() async {
        let items = await results("top left")
        #expect(items.first?.title == "Window: Top Left Quarter")
        #expect(items.first?.icon.symbolName == "rectangle.inset.topleading.filled")
    }

    @Test func scoreIsHalfPlusFourTenthsFuzzy() async throws {
        for query in ["maximize", "max", "ctr", "left half", "restore"] {
            for item in await results(query) {
                let bare = item.title.replacingOccurrences(of: "Window: ", with: "")
                let fuzzy = [item.title, bare].compactMap { FuzzyMatcher.score(query: query, candidate: $0)?.score }.max()
                #expect(item.score == 0.5 + 0.4 * (fuzzy ?? -1), "\(query) -> \(item.title)")
                #expect(item.score >= 0.5 && item.score <= 0.9)
            }
        }
        let exact = try #require(await results("maximize").first)
        #expect(exact.title == "Window: Maximize")
        #expect(exact.score > 0.8)
    }

    @Test func subtitleShowsTheBoundKeyOrNoShortcut() async throws {
        let combo = try #require(KeyCombo(string: "⌃⌥←"))
        hotkeys.states["windows.leftHalf"] = .active(combo)
        hotkeys.states["windows.rightHalf"] = .suspended(try #require(KeyCombo(string: "⌃⌥→")))
        hotkeys.states["windows.topHalf"] = .conflict(combo, .reservedBySystem(name: "x"))
        hotkeys.states["windows.restore"] = .active(try #require(KeyCombo(string: "⌃⌥R")))
        func subtitle(_ id: String) -> String? { provider.items(matching: "window").first { $0.id == "windows.commands:\(id)" }?.subtitle }
        #expect(subtitle("leftHalf") == "⌃⌥←")
        #expect(subtitle("rightHalf") == "⌃⌥→")
        #expect(subtitle("topHalf") == "no shortcut")              // conflicted: does not fire
        #expect(subtitle("bottomHalf") == "no shortcut")           // unbound
        #expect(subtitle("topLeft") == "no shortcut")
        #expect(subtitle("restore") == "⌃⌥R")
    }

    @Test func rowsActOnTheTargetApp() async throws {
        let target = NSRunningApplication.current
        let item = try #require(await results("top left quarter").first)
        let outcome = await item.action(context(target))
        guard case .dismiss = outcome else {
            Issue.record("expected dismiss")
            return
        }
        #expect(performer.commands.count == 1)
        #expect(performer.commands[0].command == .snap(.topLeft))
        #expect(performer.commands[0].pid == target.processIdentifier)

        let restore = try #require(await results("window: restore").first)
        _ = await restore.action(context(nil))
        #expect(performer.commands.last?.command == .restore)
        #expect(performer.commands.last?.pid == nil)
    }

    @Test func layoutRowsAppearForSavedLayouts() async throws {
        store.save(WindowLayout(name: "Desk", signature: "s", windows: [
            LayoutWindow(bundleID: "a", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 1, height: 1)),
            LayoutWindow(bundleID: "a", order: 1, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 1, height: 1)),
            LayoutWindow(bundleID: "b", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 1, height: 1)),
        ], savedAt: nil))
        let desk = try #require(await results("layout desk").first)
        #expect(desk.title == "Layout: Desk")
        #expect(desk.subtitle == "3 windows in 2 apps")
        #expect(desk.id == "windows.commands:layout:Desk")
        _ = await desk.action(context(nil))
        #expect(performer.applied == ["Desk"])

        let save = try #require(await results("save window layout").first)
        #expect(save.title == "Save Window Layout…")
        _ = await save.action(context(nil))
        #expect(performer.saveRequests == 1)

        store.delete("Desk")
        #expect(await results("layout desk").allSatisfy { $0.title != "Layout: Desk" })
    }

    @Test func unrelatedQueriesYieldNothing() async {
        #expect(await results("zzzzqq").isEmpty)
    }
}

private extension CommandIcon {
    var symbolName: String? {
        if case .symbol(let name) = self { return name }
        return nil
    }
}
