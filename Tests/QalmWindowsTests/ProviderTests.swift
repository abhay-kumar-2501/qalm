import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@MainActor final class FakePerformer: WindowCommandPerforming {
    private(set) var commands: [(command: WindowCommand, pid: pid_t?)] = []
    private(set) var applied: [String] = []
    private(set) var saveRequests = 0
    private(set) var captures = 0
    private(set) var savedNames: [String] = []
    private(set) var pickerRequests: [pid_t?] = []
    private(set) var snapshotCalls = 0
    var captureSucceeds = true
    var snapshot: WindowPreviewSnapshot?
    var pendingLayout: WindowLayout?

    func performWindowCommand(_ command: WindowCommand, targetPID: pid_t?) { commands.append((command, targetPID)) }
    func applyLayout(named name: String) { applied.append(name) }
    func saveLayoutInteractively() async { saveRequests += 1 }
    func captureLayoutForNaming() -> Bool {
        captures += 1
        guard captureSucceeds else { return false }
        pendingLayout = WindowLayout(name: "", signature: "s", windows: [
            LayoutWindow(bundleID: "a", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 1)),
            LayoutWindow(bundleID: "b", order: 0, display: .builtIn, frame: LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1)),
        ], savedAt: nil)
        return true
    }
    func savePendingLayout(named name: String) -> Bool {
        savedNames.append(name)
        pendingLayout = nil
        return true
    }
    func openPicker(targetPID: pid_t?) { pickerRequests.append(targetPID) }
    func previewSnapshot() -> WindowPreviewSnapshot? {
        snapshotCalls += 1
        return snapshot
    }
    func layoutPreview(_ layout: WindowLayout) -> [MiniScreenSpec] {
        MiniScreenBuilder.layoutSpecs(layout, screens: Layouts.single)
    }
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
        #expect(performer.snapshotCalls == 0)
    }

    @Test func oneRowPerSnapActionPlusRestoreAndSave() {
        // The empty-match path: query "w" matches every "Window: ..." row.
        let items = provider.items(matching: "window")
        let ids = Set(items.map(\.id))
        for action in SnapAction.allCases { #expect(ids.contains("windows.commands:\(action.rawValue)"), "\(action)") }
        #expect(ids.contains("windows.commands:restore"))
        #expect(ids.contains("windows.commands:picker"))
        let titles = Set(items.map(\.title))
        #expect(titles.contains("Window: Top Left Quarter"))
        #expect(titles.contains("Window: Move to Next Display"))
        #expect(titles.contains("Window: Restore"))
        #expect(items.filter { $0.id.hasPrefix("windows.commands:") }.count == Set(items.map(\.id)).count)
        // The screen is read once per query, however many rows match.
        #expect(performer.snapshotCalls == 1)
    }

    @Test func titlesAreWindowColonActionTitle() async {
        let items = await results("top left")
        #expect(items.first?.title == "Window: Top Left Quarter")
        #expect(items.first?.icon.symbolName == "rectangle.inset.topleading.filled")
    }

    @Test func scoreIsHalfPlusFourTenthsFuzzy() async throws {
        for query in ["maximize", "max", "ctr", "left half", "restore"] {
            for item in await results(query) where item.id != "windows.commands:picker" {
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

    /// The bound key moved from the subtitle to a `.shortcut` accessory.
    @Test func accessoryShowsTheBoundKeyOrNothing() async throws {
        let combo = try #require(KeyCombo(string: "⌃⌥←"))
        hotkeys.states["windows.leftHalf"] = .active(combo)
        hotkeys.states["windows.rightHalf"] = .suspended(try #require(KeyCombo(string: "⌃⌥→")))
        hotkeys.states["windows.topHalf"] = .conflict(combo, .reservedBySystem(name: "x"))
        hotkeys.states["windows.restore"] = .active(try #require(KeyCombo(string: "⌃⌥R")))
        hotkeys.states["windows.maximize"] = .active(try #require(KeyCombo(string: "⌃⌥Return")))
        func item(_ id: String) -> CommandItem? { provider.items(matching: "window").first { $0.id == "windows.commands:\(id)" } }
        #expect(item("leftHalf")?.accessory == .shortcut(["⌃", "⌥", "←"]))
        #expect(item("rightHalf")?.accessory == .shortcut(["⌃", "⌥", "→"]))
        #expect(item("topHalf")?.accessory == nil)              // conflicted: does not fire
        #expect(item("bottomHalf")?.accessory == nil)           // unbound
        #expect(item("restore")?.accessory == .shortcut(["⌃", "⌥", "R"]))
        #expect(item("maximize")?.accessory == .shortcut(["⌃", "⌥", "Return"]))
        #expect(item("leftHalf")?.subtitle == nil)
        // The string form is kept for other callers.
        #expect(provider.shortcut(for: "windows.leftHalf") == "⌃⌥←")
        #expect(provider.shortcut(for: "windows.topHalf") == "no shortcut")
    }

    @Test func windowRowsPreviewTheTargetsDisplayWithTheGhost() throws {
        performer.snapshot = WindowPreviewSnapshot(
            screens: Layouts.sideBySide, details: [ScreenDetails(name: "Built-in"), ScreenDetails(name: "Studio")],
            windows: [CGWindowEntry(pid: 5, windowNumber: 1, frame: rect(100, 100, 800, 600))],
            target: rect(100, 100, 800, 600), bundlePaths: [5: "/Applications/TextEdit.app"])
        let items = provider.items(matching: "window")
        func spec(_ id: String) -> MiniScreenSpec? {
            guard case .miniScreen(let spec) = items.first(where: { $0.id == "windows.commands:\(id)" })?.preview else { return nil }
            return spec
        }
        let left = try #require(spec("leftHalf"))
        #expect(left.name == "Built-in")
        #expect(left.ghost == MiniScreenSpec.unitRect(rect(0, 37, 735, 849), in: rect(0, 0, 1470, 956)))
        #expect(left.windows.last?.emphasis == .target)
        #expect(left.windows.last?.iconPath == "/Applications/TextEdit.app")
        #expect(items.first { $0.id == "windows.commands:leftHalf" }?.status == "735 × 849 pt")
        // Display moves preview the destination display.
        let next = try #require(spec("nextDisplay"))
        #expect(next.name == "Studio")
        #expect(next.ghost != nil)
        // Restore and the picker row show the target without a ghost.
        #expect(spec("restore")?.ghost == nil)
        #expect(spec("picker")?.windows.last?.emphasis == .target)
    }

    @Test func withoutATargetFrameTheGhostUsesAWindowOnThePrimary() throws {
        performer.snapshot = WindowPreviewSnapshot(screens: Layouts.single, details: [], windows: [], target: nil,
                                                   bundlePaths: [:])
        guard case .miniScreen(let spec) = provider.items(matching: "maximize").first?.preview else {
            Issue.record("no preview")
            return
        }
        #expect(spec.windows.isEmpty)
        #expect(spec.ghost == MiniScreenSpec.unitRect(rect(0, 37, 1470, 849), in: rect(0, 0, 1470, 956)))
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

    @Test func arrangeWindowOpensThePickerOnTheTargetApp() async throws {
        hotkeys.states["windows.picker"] = .unbound
        let item = try #require(await results("arrange window").first)
        #expect(item.title == "Arrange window")
        #expect(item.accessory == nil)
        let target = NSRunningApplication.current
        _ = await item.action(context(target))
        #expect(performer.pickerRequests == [target.processIdentifier])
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
        #expect(desk.accessory == .text("3 windows"))
        #expect(desk.id == "windows.commands:layout:Desk")
        guard case .screens(let specs, let caption) = desk.preview else {
            Issue.record("expected a screens preview")
            return
        }
        #expect(specs.count == 1)
        #expect(specs[0].windows.count == 3)
        #expect(caption == ["3 windows in 2 apps"])
        _ = await desk.action(context(nil))
        #expect(performer.applied == ["Desk"])

        store.delete("Desk")
        #expect(await results("layout desk").allSatisfy { $0.title != "Layout: Desk" })
    }

    /// "Save window layout…" captures first, then the name is typed in the bar (no alert).
    @Test func savingALayoutIsNamedInTheBar() async throws {
        let save = try #require(await results("save window layout").first)
        #expect(save.title == "Save Window Layout…")
        let outcome = await save.action(context(nil))
        guard case .replaceQuery(let query) = outcome else {
            Issue.record("expected replaceQuery")
            return
        }
        #expect(query == "save layout ")
        #expect(performer.captures == 1)
        #expect(performer.saveRequests == 0)                  // the alert path is not used

        let empty = try #require(await results("save layout ").first)
        #expect(empty.title == "Save layout as ‘Layout 1’")
        let named = await results("save layout Home office")
        #expect(named.count == 1)
        let row = try #require(named.first)
        #expect(row.title == "Save layout as ‘Home office’")
        #expect(row.accessory == .text("2 windows"))
        guard case .screens(let specs, _) = row.preview else {
            Issue.record("expected the captured arrangement as preview")
            return
        }
        #expect(specs.first?.windows.count == 2)
        let saved = await row.action(context(nil))
        guard case .dismiss = saved else {
            Issue.record("expected dismiss")
            return
        }
        #expect(performer.savedNames == ["Home office"])

        // An existing name says it replaces.
        store.save(WindowLayout(name: "Desk", signature: "s", windows: [], savedAt: nil))
        #expect(await results("save layout desk").first?.subtitle == "Replaces the layout with this name")
    }

    @Test func nothingToCaptureKeepsTheBarOpen() async throws {
        performer.captureSucceeds = false
        let save = try #require(await results("save window layout").first)
        guard case .keepOpen = await save.action(context(nil)) else {
            Issue.record("expected keepOpen")
            return
        }
    }

    @Test func layoutNameParsing() {
        #expect(WindowCommandsProvider.layoutName(fromQuery: "save layout ") == "")
        #expect(WindowCommandsProvider.layoutName(fromQuery: "Save Layout Desk ") == "Desk")
        #expect(WindowCommandsProvider.layoutName(fromQuery: "save layout") == nil)
        #expect(WindowCommandsProvider.layoutName(fromQuery: "layout desk") == nil)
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
