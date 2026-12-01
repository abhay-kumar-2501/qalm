import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@Suite struct MiniScreenBuilderTests {
    /// Built-in display (AX frame 0, 0, 1470, 956) with an external on the right.
    let screens = Layouts.sideBySide

    func window(_ pid: pid_t, _ number: UInt32, _ frame: CGRect) -> CGWindowEntry {
        CGWindowEntry(pid: pid, windowNumber: number, frame: frame)
    }

    @Test func specOfTheBuiltInDisplay() throws {
        let windows = [window(1, 10, rect(0, 37, 735, 849)),          // front
                       window(2, 11, rect(1600, 100, 800, 600)),      // on the external
                       window(3, 12, rect(735, 37, 735, 849))]        // back
        let details = ScreenDetails(name: "Built-in Retina Display", notch: rect(0.44, 0, 0.12, 0.033),
                                    wallpaperPath: "/tmp/wall.heic")
        let spec = try #require(MiniScreenBuilder.spec(screenAt: 0, screens: screens, details: details, windows: windows,
                                                       bundlePath: { "/Applications/App\($0).app" },
                                                       target: rect(0, 37, 735, 849), ghost: rect(735, 37, 735, 849)))
        #expect(abs(spec.aspect - 1470.0 / 956) < 1e-9)
        #expect(spec.visible == MiniScreenSpec.unitRect(rect(0, 37, 1470, 849), in: rect(0, 0, 1470, 956)))
        #expect(spec.notch == details.notch)
        #expect(spec.wallpaperPath == "/tmp/wall.heic")
        #expect(spec.name == "Built-in Retina Display")
        // Back to front; the external's window is left out; the front window is the target.
        #expect(spec.windows.count == 2)
        #expect(spec.windows[0].iconPath == "/Applications/App3.app")
        #expect(spec.windows[0].emphasis == .normal)
        #expect(spec.windows[1].emphasis == .target)
        #expect(spec.windows[1].frame == CGRect(x: 0, y: 37.0 / 956, width: 0.5, height: 849.0 / 956))
        #expect(spec.ghost == CGRect(x: 0.5, y: 37.0 / 956, width: 0.5, height: 849.0 / 956))
        #expect(spec.spokenDescription.contains("right half"))
    }

    @Test func targetMissingFromTheWindowListIsAddedInFront() throws {
        let spec = try #require(MiniScreenBuilder.spec(screenAt: 0, screens: screens,
                                                       windows: [window(1, 1, rect(0, 37, 400, 400))],
                                                       target: rect(100, 100, 800, 600)))
        #expect(spec.windows.count == 2)
        #expect(spec.windows.last?.emphasis == .target)
        #expect(spec.windows.filter { $0.emphasis == .target }.count == 1)
    }

    @Test func targetBehindOtherWindowsIsMovedToTheFront() throws {
        let spec = try #require(MiniScreenBuilder.spec(screenAt: 0, screens: screens,
                                                       windows: [window(1, 1, rect(0, 37, 400, 400)),
                                                                 window(2, 2, rect(100, 100, 800, 600))],
                                                       target: rect(100, 100, 800, 600)))
        #expect(spec.windows.map(\.emphasis) == [.normal, .target])
    }

    @Test func externalDisplayInItsOwnUnitSpace() throws {
        let spec = try #require(MiniScreenBuilder.spec(screenAt: 1, screens: screens,
                                                       windows: [window(2, 11, rect(1470, -284, 1280, 720))]))
        #expect(abs(spec.aspect - 2560.0 / 1440) < 1e-9)
        #expect(spec.windows.first?.frame == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(spec.visible.minY == 24.0 / 1440)                    // 24 pt menu bar, no Dock
        #expect(MiniScreenBuilder.spec(screenAt: 5, screens: screens) == nil)
    }

    @Test func notchFromSafeAreaAndAuxiliaryAreas() throws {
        let frame = rect(0, 0, 1470, 956)
        // Local areas (as on the primary display).
        let notch = try #require(MiniScreenBuilder.notchUnit(frame: frame, safeAreaTop: 32,
                                                             leftArea: rect(0, 924, 645, 32),
                                                             rightArea: rect(825, 924, 645, 32)))
        #expect(abs(notch.minX - 645.0 / 1470) < 1e-9)
        #expect(abs(notch.width - 180.0 / 1470) < 1e-9)
        #expect(abs(notch.height - 32.0 / 956) < 1e-9)
        #expect(notch.minY == 0)
        // Global areas on a display that does not start at x 0.
        let shifted = rect(1470, -200, 1470, 956)
        let global = try #require(MiniScreenBuilder.notchUnit(frame: shifted, safeAreaTop: 32,
                                                              leftArea: rect(1470, 724, 645, 32),
                                                              rightArea: rect(2295, 724, 645, 32)))
        #expect(abs(global.minX - notch.minX) < 1e-9)
        // No notch.
        #expect(MiniScreenBuilder.notchUnit(frame: frame, safeAreaTop: 0, leftArea: nil, rightArea: nil) == nil)
        #expect(MiniScreenBuilder.notchUnit(frame: frame, safeAreaTop: 32, leftArea: nil, rightArea: rect(0, 0, 10, 10)) == nil)
    }

    @Test func positionGlyphFillsTheWindowWithoutWallpaper() {
        let glyph = MiniScreenBuilder.positionGlyph(frame: rect(735, 37, 735, 849), screens: Layouts.single)
        #expect(glyph.wallpaperPath == nil)
        #expect(glyph.ghost == CGRect(x: 0.5, y: 37.0 / 956, width: 0.5, height: 849.0 / 956))
        #expect(glyph.windows.isEmpty)
        // A window on the external display draws that display.
        let external = MiniScreenBuilder.positionGlyph(frame: rect(1470, -284, 1280, 720), screens: screens)
        #expect(abs(external.aspect - 2560.0 / 1440) < 1e-9)
        #expect(MiniScreenBuilder.positionGlyph(frame: nil, screens: screens) == .placeholder)
    }

    @Test func layoutSpecsDimAppsThatAreNotRunning() {
        let layout = WindowLayout(name: "Desk", signature: "s", windows: [
            LayoutWindow(bundleID: "com.a", order: 0, display: .builtIn, frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 1)),
            LayoutWindow(bundleID: "com.b", order: 0, display: .builtIn, frame: LayoutFrame(x: 0.5, y: 0, width: 0.5, height: 1)),
            LayoutWindow(bundleID: "com.c", order: 0, display: .external(0), frame: LayoutFrame(x: 0, y: 0, width: 1, height: 1)),
        ], savedAt: Date(timeIntervalSince1970: 1_764_331_200))       // 28 Nov 2025
        var built = Layouts.builtIn
        built.isBuiltIn = true
        let specs = MiniScreenBuilder.layoutSpecs(layout, screens: [built, Layouts.externalRight],
                                                  iconPath: { "/Applications/\($0).app" }, isRunning: { $0 != "com.b" })
        #expect(specs.count == 2)
        #expect(specs[0].windows.map(\.emphasis) == [.normal, .dimmed])
        #expect(specs[0].windows[0].iconPath == "/Applications/com.a.app")
        #expect(specs[0].windows[0].frame == MiniScreenSpec.unitRect(rect(0, 37, 735, 849), in: rect(0, 0, 1470, 956)))
        #expect(abs(specs[1].aspect - 2560.0 / 1440) < 1e-9)
        #expect(specs[0].name == "Built-in display")
        // A display not attached now is still drawn (16:10).
        let alone = MiniScreenBuilder.layoutSpecs(layout, screens: [built])
        #expect(alone.count == 2)
        #expect(MiniScreenBuilder.layoutCaption(layout).first?.hasPrefix("3 windows in 3 apps · saved ") == true)
    }

    @Test func buildingASpecIsCheap() {
        // 60 windows over two displays: well under the 2 ms budget per build.
        var windows: [CGWindowEntry] = []
        for i in 0..<60 {
            let x = CGFloat(i * 37 % 3000), y = CGFloat(i * 13 % 800)
            windows.append(window(pid_t(i % 7), UInt32(i), rect(x, y, 600, 400)))
        }
        let clock = ContinuousClock()
        let runs = 50
        let elapsed = clock.measure {
            for _ in 0..<runs {
                _ = MiniScreenBuilder.spec(screenAt: 0, screens: screens, windows: windows, target: windows[3].frame,
                                           ghost: rect(0, 37, 735, 849))
            }
        }
        #expect(elapsed / runs < .milliseconds(2))
    }
}

@MainActor @Suite struct MiniScreenFactoryTests {
    @Test func oneWindowListCallPerSpecAndTheTargetsDisplay() throws {
        let sources = FakeMiniSources(screens: Layouts.sideBySide,
                                      windows: [CGWindowEntry(pid: 4, windowNumber: 9, frame: rect(1600, 0, 400, 400))],
                                      paths: [4: "/Applications/Four.app"])
        let factory = MiniScreenFactory(sources: sources, windows: FakeWindowProvider(nil))
        let spec = try #require(factory.spec(target: rect(1600, 0, 400, 400), ghost: nil))
        #expect(sources.windowListCalls == 1)
        #expect(spec.name == "Display 2")
        #expect(spec.windows.count == 1)
        #expect(spec.windows[0].emphasis == .target)
        #expect(spec.windows[0].iconPath == "/Applications/Four.app")
        // No target (no Accessibility): the primary display, chrome and ghost only.
        let bare = try #require(factory.spec(target: nil, ghost: rect(0, 37, 735, 849), includeWindows: false))
        #expect(bare.name == "Display 1")
        #expect(bare.windows.isEmpty)
        #expect(bare.ghost != nil)
        #expect(sources.windowListCalls == 1)
        #expect(factory.targetFrame(pid: nil) == nil)
    }
}
