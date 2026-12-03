import CoreGraphics
import Foundation
import Testing
@testable import QalmWindows

private func builtIn(_ info: ScreenInfo) -> ScreenInfo {
    var info = info
    info.isBuiltIn = true
    return info
}

/// Built-in display with an external to its right.
private let deskScreens = [builtIn(Layouts.builtIn), Layouts.externalRight]
/// Only the external display is attached (clamshell).
private let externalOnly = [Layouts.externalRight]

@Suite struct LayoutMathTests {
    let visible = rect(0, 37, 1470, 849)

    @Test func fractionsAndFramesRoundTrip() {
        let frames = [rect(0, 37, 735, 849), rect(735, 37, 735, 425), rect(100, 100, 800, 600),
                      rect(0, 37, 1470, 849), rect(1000, 700, 470, 186)]
        for frame in frames {
            let fractions = LayoutMath.fractions(of: frame, in: visible)
            let back = LayoutMath.frame(fractions, in: visible)
            #expect(SnapGeometry.matches(back, frame, tolerance: 1), "\(frame) -> \(back)")
        }
    }

    @Test func fractionsAreRelativeToTheVisibleFrame() {
        let f = LayoutMath.fractions(of: rect(735, 37 + 424.5, 735, 424.5), in: visible)
        #expect(f == LayoutFrame(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(LayoutMath.fractions(of: visible, in: visible) == LayoutFrame(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func framesScaleToAnotherDisplay() {
        let target = rect(1470, -200, 2560, 1416)
        let half = LayoutMath.frame(LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1), in: target)
        #expect(half == rect(2750, -200, 1280, 1416))
    }

    @Test func framesAreClampedInsideTheDisplay() {
        let f = LayoutMath.frame(LayoutFrame(x: 0.9, y: 0.9, width: 0.5, height: 0.5), in: visible)
        #expect(visible.contains(f))
        let huge = LayoutMath.frame(LayoutFrame(x: -1, y: -1, width: 3, height: 3), in: visible)
        #expect(huge == visible)
        let tiny = LayoutMath.frame(LayoutFrame(x: 0, y: 0, width: 0, height: 0), in: visible)
        #expect(tiny.width >= 1 && tiny.height >= 1)
    }

    @Test func degenerateVisibleFrameDoesNotDivideByZero() {
        let f = LayoutMath.fractions(of: rect(0, 0, 10, 10), in: .zero)
        #expect(f == LayoutFrame(x: 0, y: 0, width: 1, height: 1))
    }
}

@Suite struct DisplayRoleTests {
    @Test func builtInAndMainExternal() {
        let ax = ScreenGeometry.axScreens(deskScreens)
        #expect(LayoutMath.roles(for: ax) == [.builtIn, .external(0)])
    }

    @Test func externalsAreRankedPrimaryFirstThenLeftToRight() {
        let left = ScreenInfo(frame: rect(-1920, 0, 1920, 1080), visibleFrame: rect(-1920, 0, 1920, 1056))
        let ax = ScreenGeometry.axScreens([builtIn(Layouts.builtIn), Layouts.externalRight, left])
        #expect(LayoutMath.roles(for: ax) == [.builtIn, .external(1), .external(0)])
        // Without a built-in display the primary one is the main external.
        let desktop = ScreenGeometry.axScreens([Layouts.externalRight, left])
        #expect(LayoutMath.roles(for: desktop) == [.external(0), .external(1)])
    }

    @Test func singleExternalOnlyMachine() {
        #expect(LayoutMath.roles(for: ScreenGeometry.axScreens(externalOnly)) == [.external(0)])
        #expect(LayoutMath.roles(for: []) == [])
    }

    @Test func roleLookupAndFallbacks() {
        let both: [DisplayRole] = [.builtIn, .external(0)]
        #expect(LayoutMath.screenIndex(for: .builtIn, roles: both) == 0)
        #expect(LayoutMath.screenIndex(for: .external(0), roles: both) == 1)
        // The second external is gone: the last external stands in.
        #expect(LayoutMath.screenIndex(for: .external(1), roles: both) == 1)
        // The external is gone: the built-in display stands in.
        #expect(LayoutMath.screenIndex(for: .external(0), roles: [.builtIn]) == 0)
        // The built-in display is gone (clamshell): the main external stands in.
        #expect(LayoutMath.screenIndex(for: .builtIn, roles: [.external(0)]) == 0)
        #expect(LayoutMath.screenIndex(for: .builtIn, roles: []) == nil)
    }

    @Test func roleCodableAsString() throws {
        let data = try JSONEncoder().encode([DisplayRole.builtIn, .external(2)])
        #expect(String(decoding: data, as: UTF8.self) == "[\"builtIn\",\"external2\"]")
        #expect(try JSONDecoder().decode([DisplayRole].self, from: data) == [.builtIn, .external(2)])
        #expect(DisplayRole(key: "external-1") == nil)
        #expect(DisplayRole(key: "garbage") == nil)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([DisplayRole].self, from: Data("[\"x\"]".utf8)) }
    }

    @Test func signatureDescribesTheArrangement() {
        let desk = LayoutMath.signature(ScreenGeometry.axScreens(deskScreens))
        #expect(desk == "builtIn:1470x956@0,0|external0:2560x1440@1470,-284")
        #expect(desk == LayoutMath.signature(ScreenGeometry.axScreens(deskScreens)))
        #expect(desk != LayoutMath.signature(ScreenGeometry.axScreens([builtIn(Layouts.builtIn)])))
        #expect(desk != LayoutMath.signature(ScreenGeometry.axScreens(externalOnly)))
        // A different resolution is a different arrangement.
        var smaller = deskScreens
        smaller[1].frame.size = CGSize(width: 1920, height: 1080)
        #expect(desk != LayoutMath.signature(ScreenGeometry.axScreens(smaller)))
    }
}

@MainActor @Suite struct LayoutCaptureTests {
    @Test func recordsOnScreenWindowsAsFractionsWithRoles() throws {
        let ax = ScreenGeometry.axScreens(deskScreens)
        let windows = [
            LayoutWindowInfo(bundleID: "com.a", order: 0, frame: rect(0, 37, 735, 849), isOnScreen: true, isMinimized: false),
            LayoutWindowInfo(bundleID: "com.a", order: 1, frame: rect(735, 37, 735, 849), isOnScreen: false, isMinimized: false),
            LayoutWindowInfo(bundleID: "com.b", order: 0, frame: rect(1470, -260, 1280, 1416), isOnScreen: true, isMinimized: false),
            LayoutWindowInfo(bundleID: "com.c", order: 0, frame: rect(0, 37, 100, 100), isOnScreen: true, isMinimized: true),
            LayoutWindowInfo(bundleID: "com.d", order: 0, frame: nil, isOnScreen: true, isMinimized: false),
        ]
        let layout = LayoutCapture.capture(name: "Desk", windows: windows, screens: ax,
                                           now: Date(timeIntervalSince1970: 0))
        #expect(layout.name == "Desk")
        #expect(layout.signature == LayoutMath.signature(ax))
        #expect(layout.windows.count == 2)           // off-screen, minimized and frameless windows are skipped
        #expect(layout.windows[0] == LayoutWindow(bundleID: "com.a", order: 0, display: .builtIn,
                                                  frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 1)))
        let second = layout.windows[1]
        #expect(second.bundleID == "com.b" && second.display == .external(0))
        #expect(abs(second.frame.width - 0.5) < 0.001 && second.frame.height == 1)
        #expect(layout.appCount == 2)
    }

    @Test func applierCaptureUsesTheEnumeratorAndScreens() {
        let enumerator = FakeLayoutEnumerator()
        enumerator.add("com.a", rect(0, 37, 1470, 849))
        let applier = WindowLayoutApplier(enumerator: enumerator, screens: FakeScreens(deskScreens))
        let layout = applier.capture(name: "X")
        #expect(layout.windows.map(\.bundleID) == ["com.a"])
        #expect(layout.windows[0].frame == LayoutFrame(x: 0, y: 0, width: 1, height: 1))
    }
}

@MainActor @Suite struct LayoutApplierTests {
    let enumerator = FakeLayoutEnumerator()

    func applier(_ screens: [ScreenInfo] = deskScreens) -> WindowLayoutApplier {
        WindowLayoutApplier(enumerator: enumerator, screens: FakeScreens(screens))
    }

    func layout(_ windows: [LayoutWindow], screens: [ScreenInfo] = deskScreens) -> WindowLayout {
        WindowLayout(name: "Desk", signature: LayoutMath.signature(ScreenGeometry.axScreens(screens)),
                     windows: windows, savedAt: nil)
    }

    func entry(_ bundleID: String, order: Int = 0, display: DisplayRole = .builtIn,
               _ frame: LayoutFrame = LayoutFrame(x: 0, y: 0, width: 0.5, height: 1)) -> LayoutWindow {
        LayoutWindow(bundleID: bundleID, order: order, display: display, frame: frame)
    }

    @Test func matchesWindowsByBundleIDAndOrderAndPlacesThem() {
        let first = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300))
        let second = enumerator.add("com.a", order: 1, rect(320, 320, 400, 300))
        let other = enumerator.add("com.b", order: 0, rect(10, 10, 200, 200))
        let result = applier().apply(layout([
            entry("com.a", order: 0, LayoutFrame(x: 0, y: 0, width: 0.5, height: 1)),
            entry("com.a", order: 1, LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1)),
        ]))
        #expect(result == LayoutApplyResult(moved: 2, skipped: 0, arrangementChanged: false))
        #expect(first.current == rect(0, 37, 735, 849))
        #expect(second.current == rect(735, 37, 735, 849))
        #expect(other.calls.isEmpty)                       // extra windows are left alone
    }

    func titled(_ bundleID: String, order: Int, title: String?, number: Int?, x: Double) -> LayoutWindow {
        var e = entry(bundleID, order: order, LayoutFrame(x: x, y: 0, width: 0.5, height: 1))
        e.title = title
        e.windowNumber = number
        return e
    }

    @Test func sameAppWindowsMatchByWindowNumberNotByPositionInTheList() {
        // The app's own window order changed since the save (a window was raised): by position the
        // two would swap.
        let b = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300), title: "B", number: 12)
        let a = enumerator.add("com.a", order: 1, rect(320, 320, 400, 300), title: "A", number: 11)
        let result = applier().apply(layout([
            titled("com.a", order: 0, title: "A", number: 11, x: 0),
            titled("com.a", order: 1, title: "B", number: 12, x: 0.5),
        ]))
        #expect(result.moved == 2)
        #expect(a.current == rect(0, 37, 735, 849))
        #expect(b.current == rect(735, 37, 735, 849))
    }

    @Test func fallsBackToTitleWhenWindowNumbersAreStale() {
        let b = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300), title: "B", number: 90)
        let a = enumerator.add("com.a", order: 1, rect(320, 320, 400, 300), title: "A", number: 91)
        applier().apply(layout([
            titled("com.a", order: 0, title: "A", number: 11, x: 0),
            titled("com.a", order: 1, title: "B", number: 12, x: 0.5),
        ]))
        #expect(a.current == rect(0, 37, 735, 849))
        #expect(b.current == rect(735, 37, 735, 849))
    }

    @Test func equalTitlesPickTheWindowNearestTheSavedFrame() {
        let far = enumerator.add("com.a", order: 0, rect(900, 500, 400, 300), title: "Untitled")
        let near = enumerator.add("com.a", order: 1, rect(10, 40, 700, 800), title: "Untitled")
        applier().apply(layout([titled("com.a", order: 0, title: "Untitled", number: nil, x: 0)]))
        #expect(near.current == rect(0, 37, 735, 849))
        #expect(far.current == rect(900, 500, 400, 300))
    }

    @Test func oneLiveWindowIsNeverClaimedTwice() {
        let only = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300), title: "A", number: 11)
        let result = applier().apply(layout([
            titled("com.a", order: 0, title: "A", number: 11, x: 0),
            titled("com.a", order: 0, title: "A", number: 11, x: 0.5),
        ]))
        #expect(result.moved == 1 && result.skipped == 1)
        #expect(only.current == rect(0, 37, 735, 849))
    }

    @Test func captureSavesATitleOnlyWhenTheAppHasSeveralWindows() {
        enumerator.add("com.solo", rect(0, 37, 735, 849), title: "Private doc", number: 7)
        enumerator.add("com.a", order: 0, rect(0, 37, 735, 849), title: "One", number: 8)
        enumerator.add("com.a", order: 1, rect(735, 37, 735, 849), title: "Two", number: 9)
        let saved = applier().capture(name: "X")
        #expect(saved.windows.first { $0.bundleID == "com.solo" }?.title == nil)
        #expect(saved.windows.first { $0.bundleID == "com.solo" }?.windowNumber == 7)
        #expect(saved.windows.filter { $0.bundleID == "com.a" }.map(\.title) == ["One", "Two"])
    }

    @Test func aWindowNumberAloneIsNotTrustedAfterARebootReusedIt() {
        // Number 11 now belongs to "B", but the entry saved 11 for "A": A is found by title.
        let b = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300), title: "B", number: 11)
        let a = enumerator.add("com.a", order: 1, rect(320, 320, 400, 300), title: "A", number: 50)
        applier().apply(layout([titled("com.a", order: 0, title: "A", number: 11, x: 0)]))
        #expect(a.current == rect(0, 37, 735, 849))
        #expect(b.current == rect(300, 300, 400, 300))
    }

    @Test func aSureMatchIsNotStolenByAnEarlierEntrysGuess() {
        // Entry 0 has no number or title (order fallback is position 1, window w1); entry 1 matches
        // window 0 exactly by number and title, so it wins it in the first pass.
        let w0 = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300), title: "A", number: 21)
        let w1 = enumerator.add("com.a", order: 1, rect(320, 320, 400, 300), title: "Z", number: 22)
        var guess = entry("com.a", order: 1, LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))
        guess.title = nil
        applier().apply(layout([guess, titled("com.a", order: 0, title: "A", number: 21, x: 0.5)]))
        #expect(w0.current == rect(735, 37, 735, 849))
        #expect(w1.current == rect(0, 37, 735, 849))
    }

    @Test func applyRecordingMovesReturnsEveryMovedWindowWithItsOldFrame() {
        let a = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300))
        let b = enumerator.add("com.b", order: 0, rect(320, 320, 400, 300))
        let (_, moves, windows) = applier().applyRecordingMoves(layout([entry("com.a"), entry("com.b")]))
        #expect(moves.count == 2)
        #expect(windows.count == 2)
        #expect(windows[0].window === a && windows[0].from == rect(300, 300, 400, 300))
        #expect(windows[1].window === b && windows[1].from == rect(320, 320, 400, 300))
    }

    @Test func usesPositionSizePositionAndOneFrameChangeGroupPerWindow() {
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        applier().apply(layout([entry("com.a")]))
        #expect(window.calls == [.position(CGPoint(x: 0, y: 37)), .size(CGSize(width: 735, height: 849)),
                                 .position(CGPoint(x: 0, y: 37))])
        #expect(window.frameChangeGroups == 1)
    }

    @Test func appsNotRunningAndMissingWindowsAreSkipped() {
        let window = enumerator.add("com.a", order: 0, rect(300, 300, 400, 300))
        let result = applier().apply(layout([
            entry("com.notrunning"),
            entry("com.a", order: 5),                       // the app has fewer windows now
            entry("com.a", order: 0),
        ]))
        #expect(result.moved == 1 && result.skipped == 2)
        #expect(window.current == rect(0, 37, 735, 849))
    }

    @Test func fullScreenAndImmovableWindowsAreSkipped() {
        let full = enumerator.add("com.full", rect(0, 0, 1470, 956))
        full.isFullScreen = true
        let fixed = enumerator.add("com.fixed", rect(300, 300, 400, 300))
        fixed.canSetPosition = false
        let result = applier().apply(layout([entry("com.full"), entry("com.fixed")]))
        #expect(result == LayoutApplyResult(moved: 0, skipped: 2, arrangementChanged: false))
        #expect(full.calls.isEmpty && fixed.calls.isEmpty)
    }

    @Test func nonResizableWindowIsMovedButNotResized() {
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        window.canSetSize = false
        let result = applier().apply(layout([entry("com.a", LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))]))
        #expect(result.moved == 1)
        #expect(window.current.size == CGSize(width: 400, height: 300))
        #expect(window.calls.allSatisfy { if case .size = $0 { return false } else { return true } })
    }

    @Test func minimumSizeIsAnchoredLikeASnap() {
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        window.minSize = CGSize(width: 900, height: 0)
        applier().apply(layout([entry("com.a", display: .builtIn,
                                      LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1))]))
        #expect(window.current.maxX == 1470)               // stays flush right
    }

    @Test func externalDisplayWindowsGoToTheExternal() {
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        applier().apply(layout([entry("com.a", display: .external(0),
                                      LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1))]))
        #expect(window.current == rect(2750, -260, 1280, 1416))
    }

    @Test func differentArrangementAppliesToTheDisplayWithTheSameRole() {
        // Saved with built-in + external; now only the external is attached.
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        let desk = layout([entry("com.a", display: .external(0), LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))])
        let result = applier(externalOnly).apply(desk)
        #expect(result.arrangementChanged)
        #expect(window.current == rect(1470, 24, 1280, 1416))

        // Saved on the built-in display; now the built-in display is shut: main external stands in.
        let other = enumerator.add("com.b", rect(300, 300, 400, 300))
        applier(externalOnly).apply(layout([entry("com.b", display: .builtIn,
                                                  LayoutFrame(x: 0, y: 0, width: 1, height: 1))]))
        #expect(other.current == rect(1470, 24, 2560, 1416))
    }

    @Test func displayWithDifferentResolutionScalesTheFractions() {
        let bigger = ScreenInfo(frame: rect(0, 0, 3000, 2000), visibleFrame: rect(0, 0, 3000, 1960), isBuiltIn: true)
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        let result = applier([bigger]).apply(layout([entry("com.a", LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1))]))
        #expect(result.arrangementChanged)
        #expect(window.current == rect(1500, 40, 1500, 1960))
    }

    @Test func emptyLayoutAndNoScreensDoNothing() {
        let window = enumerator.add("com.a", rect(300, 300, 400, 300))
        #expect(applier().apply(layout([])) == LayoutApplyResult(moved: 0, skipped: 0, arrangementChanged: false))
        let result = applier([]).apply(layout([entry("com.a")]))
        #expect(result.moved == 0 && result.skipped == 1)
        #expect(window.calls.isEmpty)
    }
}

@MainActor @Suite struct LayoutStoreTests {
    let directory = temporaryDirectory()

    func sample(_ name: String, windows: Int = 2) -> WindowLayout {
        WindowLayout(name: name, signature: "sig",
                     windows: (0..<windows).map {
                         LayoutWindow(bundleID: "com.app\($0 % 2)", order: $0, display: .builtIn,
                                      frame: LayoutFrame(x: 0.25, y: 0, width: 0.5, height: 1))
                     },
                     savedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func savesToWindowLayoutsJSONAndReloads() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: directory)
        #expect(store.fileURL.lastPathComponent == "window-layouts.json")
        #expect(store.layouts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))      // nothing written until a save
        #expect(store.save(sample("Desk")))
        #expect(store.save(sample("Travel", windows: 1)))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        let again = WindowLayoutStore(directory: directory)
        #expect(again.layouts == [sample("Desk"), sample("Travel", windows: 1)])
        // No temp files are left beside it (atomic write).
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files == ["window-layouts.json"])
    }

    @Test func savingTheSameNameReplacesIt() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: directory)
        store.save(sample("Desk", windows: 1))
        store.save(sample("desk", windows: 3))
        #expect(store.layouts.count == 1)
        #expect(store.layouts[0].windows.count == 3)
        #expect(store.layout(named: "DESK") != nil)
        #expect(!store.save(sample("   ")))
    }

    @Test func renameAndDelete() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: directory)
        store.save(sample("Desk"))
        store.save(sample("Travel"))
        #expect(store.rename("Desk", to: "  Office "))
        #expect(store.layouts.map(\.name) == ["Office", "Travel"])
        #expect(!store.rename("Office", to: "travel"))          // taken
        #expect(!store.rename("Office", to: "  "))
        #expect(!store.rename("Missing", to: "X"))
        #expect(store.rename("Office", to: "office"))           // changing only the case is fine
        #expect(store.delete("OFFICE"))
        #expect(!store.delete("Office"))
        #expect(WindowLayoutStore(directory: directory).layouts.map(\.name) == ["Travel"])
    }

    @Test func suggestedNameSkipsTakenOnes() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: directory)
        #expect(store.suggestedName() == "Layout 1")
        store.save(sample("Layout 1"))
        #expect(store.suggestedName() == "Layout 2")
    }

    @Test func toleratesBadElementsAndUnknownKeys() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = """
        {"version": 7, "future": true, "layouts": [
          {"name": "Good", "signature": "s", "extra": 1,
           "windows": [{"bundleID": "com.a", "order": 0, "display": "builtIn",
                        "frame": {"x": 0, "y": 0, "width": 1, "height": 1}}]},
          {"name": 5},
          {"name": "BadRole", "signature": "s",
           "windows": [{"bundleID": "com.a", "order": 0, "display": "moon",
                        "frame": {"x": 0, "y": 0, "width": 1, "height": 1}}]},
          "junk",
          {"name": "Also good", "signature": "s", "windows": []}
        ]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("window-layouts.json"))
        let store = WindowLayoutStore(directory: directory)
        #expect(store.layouts.map(\.name) == ["Good", "Also good"])
        #expect(store.layouts[0].savedAt == nil)
    }

    @Test func unreadableFileIsSetAsideAndTreatedAsEmpty() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("window-layouts.json")
        try Data("not json at all".utf8).write(to: file)
        let store = WindowLayoutStore(directory: directory)
        #expect(store.layouts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path + ".corrupt"))
        #expect(store.save(sample("Desk")))
        #expect(WindowLayoutStore(directory: directory).layouts.map(\.name) == ["Desk"])
    }

    @Test func createsTheDataFolderOnFirstSave() {
        let nested = directory.appendingPathComponent("qalm", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: nested)
        #expect(store.save(sample("Desk")))
        #expect(FileManager.default.fileExists(atPath: nested.appendingPathComponent("window-layouts.json").path))
    }

    @Test func reloadPicksUpOutsideEdits() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WindowLayoutStore(directory: directory)
        store.save(sample("Desk"))
        let other = WindowLayoutStore(directory: directory)
        other.save(sample("Travel"))
        #expect(store.layouts.count == 1)                        // the cache does not notice by itself
        store.reload()
        #expect(store.layouts.map(\.name) == ["Desk", "Travel"])
    }
}
