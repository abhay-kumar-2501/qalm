import AppKit
import CoreGraphics
import QalmCore
import Testing
@testable import QalmIsland

/// Pixel-exact notch fit (F1 to F3), charging events (G7), always black (G8), displays and
/// system states (H1, H4), the app-icon seam and what VoiceOver reads. Fakes only.
@MainActor @Suite struct IslandSweepTests {
    /// 14" and 16" notches, default and scaled modes, at their backing scale. The raw auxiliary
    /// areas are deliberately off the pixel grid, as a scaled mode can leave them.
    struct Mode: Sendable, CustomStringConvertible {
        var name: String, width: CGFloat, height: CGFloat, left: CGFloat, notchWidth: CGFloat, safeTop: CGFloat
        var scale: CGFloat = 2
        var description: String { name }
    }
    nonisolated static let modes: [Mode] = [
        Mode(name: "14 default", width: 1512, height: 982, left: 664.3, notchWidth: 183.6, safeTop: 32),
        Mode(name: "14 more space", width: 1800, height: 1169, left: 802.2, notchWidth: 195.4, safeTop: 32),
        Mode(name: "14 larger text", width: 1352, height: 878, left: 592.7, notchWidth: 166.8, safeTop: 32),
        Mode(name: "16 default", width: 1728, height: 1117, left: 770.9, notchWidth: 186.3, safeTop: 32),
        Mode(name: "16 more space", width: 2056, height: 1329, left: 934.6, notchWidth: 187.7, safeTop: 32),
        Mode(name: "16 larger text", width: 1512, height: 982, left: 664.1, notchWidth: 183.3, safeTop: 32),
    ]

    func notch(_ m: Mode) throws -> (info: NotchInfo, frame: CGRect, raw: (min: CGFloat, max: CGFloat)) {
        let frame = CGRect(x: 0, y: 0, width: m.width, height: m.height)
        let left = CGRect(x: 0, y: m.height - m.safeTop, width: m.left, height: m.safeTop)
        let right = CGRect(x: m.left + m.notchWidth, y: m.height - m.safeTop,
                           width: m.width - m.left - m.notchWidth, height: m.safeTop)
        let info = try #require(ScreenGeometry.notch(frame: frame, safeAreaTop: m.safeTop, leftArea: left,
                                                     rightArea: right, backingScale: m.scale))
        return (info, frame, (m.left, m.left + m.notchWidth))
    }

    // MARK: F1: top edge and notch width on the backing pixel grid

    @Test(arguments: modes) func theNotchSnapsToTheBackingGridWithinHalfAPixel(m: Mode) throws {
        let (info, frame, raw) = try notch(m)
        let r = info.rect
        #expect(r.maxY == frame.maxY, "top edge is the display's y = 0")
        for (edge, was) in [(r.minX, raw.min), (r.maxX, raw.max)] {
            #expect(abs(edge - was) * m.scale <= 0.5 + 1e-9, "\(edge) vs \(was)")
            let pixels = edge * m.scale
            #expect(abs(pixels - pixels.rounded()) < 1e-9, "\(edge) is on a device pixel")
        }
        #expect(r.height == m.safeTop)
        // Unscaled read (no backing scale given) is left exactly as the system reported it.
        let untouched = ScreenGeometry.notch(frame: frame, safeAreaTop: m.safeTop,
                                             leftArea: CGRect(x: 0, y: frame.maxY - 32, width: raw.min, height: 32),
                                             rightArea: CGRect(x: raw.max, y: frame.maxY - 32, width: m.width - raw.max, height: 32))
        #expect(untouched?.rect.minX == raw.min)
    }

    // MARK: F2: every form hangs flush from the top, as tall as the notch, with no gap or overlap

    @Test(arguments: modes) func everyFormIsFlushWithTheTopAndTheBezelAndMirrored(m: Mode) throws {
        let (info, frame, _) = try notch(m)
        let screen = IslandScreen(id: 1, frame: frame,
                                  visibleFrame: CGRect(x: 0, y: 0, width: m.width, height: m.height - m.safeTop),
                                  notch: info, isBuiltIn: true, isMain: true)
        let geometry = IslandGeometry(screen: screen)
        let notch = info.rect
        let tolerance = 0.5 / m.scale
        // The menu bar band is the notch's height (safeAreaInsets.top), never a legacy bar thickness.
        #expect(geometry.bandHeight == notch.height)
        #expect(geometry.band.minY == notch.minY)
        // A display without a notch: the band is what the screen leaves out at the top.
        let plain = plainScreen(CGRect(x: 0, y: 0, width: 1920, height: 1080), band: 24)
        #expect(IslandGeometry(screen: plain).bandHeight == plain.frame.maxY - plain.visibleFrame.maxY)
        for mode in everyMode {
            let rect = geometry.rect(for: mode)
            #expect(abs(rect.maxY - frame.maxY) <= tolerance, "\(mode): no gap at the top")
            #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= tolerance, "\(mode): mirrored")
            #expect(rect.contains(notch), "\(mode)")
            if case .wings(let wings) = mode {
                // Wings with no strip are exactly as tall as the notch: no overlap below, no hairline.
                #expect(abs(rect.height - (notch.height + wings.strip)) <= tolerance, "\(mode)")
                #expect(abs(rect.minY - (notch.minY - wings.strip)) <= tolerance, "\(mode)")
            }
        }
        // Content: one padding and one ear either side, so it is equal inside and outside.
        let content = IslandWingContent(left: 22, right: 48, bar: false)
        guard case .wings(let wings) = IslandPlanner.collapsedMode(content, leftSpan: 400, rightSpan: 400) else {
            Issue.record("expected wings")
            return
        }
        #expect(wings.leftEar == wings.rightEar)
        #expect(abs(wings.left - wings.right) <= tolerance)
    }

    // MARK: G7: charging

    @Test func chargingEventsAreFullyCovered() throws {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: scheduler))
        hub.publish("power.source", .text("Battery"))
        hub.publish("battery.percent", .number(98))
        sources.update(enabled: [.power], needsFocusState: false)
        hub.publish("power.source", .text("AC"))
        scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(log.posts("power.plug").last?.title == "Charger connected")
        hub.publish("battery.percent", .number(99))
        #expect(log.posts("power.full").isEmpty)
        hub.publish("battery.percent", .number(100))
        let full = try #require(log.posts("power.full").last)
        #expect(full.title == "Fully charged")
        #expect(full.readout == .text(HUDFormat.value(100, unit: .percent)))
        #expect(full.lifetime == .transient(seconds: IslandConstants.fullSeconds))
        hub.publish("battery.percent", .number(100))                      // a repeat is not a crossing
        #expect(log.posts("power.full").count == 1)
        hub.publish("power.source", .text("Battery"))
        scheduler.advance(by: IslandConstants.plugDebounce)
        #expect(log.posts("power.plug").last?.title == "On battery")
        hub.publish("battery.percent", .number(20))
        hub.publish("battery.percent", .number(9))                        // low battery
        #expect(log.posts("power.critical").last?.readout == .text(HUDFormat.value(9, unit: .percent)))
        #expect(log.posts("power.full").count == 1)                       // never "full" off the charger
    }

    // MARK: G8: always black

    @Test func theIslandIsBlackWhateverTheAppearanceOrAccent() {
        #expect(IslandStyle.fill == .black)
        #expect(IslandStyle.primary == .white)
        #expect(IslandLevelMarkView.animation(reduceMotion: true) == nil)
    }

    // MARK: H1 / H4

    @Test func builtInPlusExternalPutsTheIslandOnTheNotchedScreenOnly() {
        let h = IslandHarness()
        h.system.screens = [defaultBuiltIn, plainScreen(CGRect(x: 1470, y: 0, width: 1920, height: 1080), id: 7)]
        let controller = h.makeController()
        controller.start()
        #expect(controller.displayModels.map(\.screen.id) == [defaultBuiltIn.id])
        #expect(h.surfaces.live.count == 1)
        controller.stop()
        #expect(h.surfaces.live.isEmpty)
    }

    @Test func aRuntimeResolutionChangeRebuildsOnTheNewNotch() throws {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        #expect(h.surfaces.live[0].display.geometry.core == defaultBuiltIn.notch?.rect)
        h.system.screens = [moreSpace]
        h.system.send(.screensChanged)
        #expect(h.surfaces.live.count == 1)                               // no stray window
        #expect(h.surfaces.live[0].display.geometry.core == moreSpace.notch?.rect)
        controller.stop()
    }

    @Test func firstLaunchWithDefaultsShowsExactlyTheNotchAndCostsNothingWhileIdle() {
        let h = IslandHarness()
        let feature = h.makeFeature()
        feature.start()
        #expect(h.surfaces.live.count == 1)
        #expect(h.surfaces.live[0].display.geometry.core == defaultBuiltIn.notch?.rect)
        #expect(h.scheduler.pending == 0)
        feature.stop()
        #expect(h.surfaces.live.isEmpty)
    }

    @Test func lockAndTheLoginWindowHideTheIslandAndWakeBringsItBack() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.power.isScreenAsleepOrLocked = true                              // sleep, lid, lock, login window
        #expect(h.surfaces.live[0].last?.visible == false)
        h.power.isScreenAsleepOrLocked = false
        #expect(h.surfaces.live[0].last?.visible == true)
        controller.stop()
    }

    // MARK: PR 4 (b): one LaunchServices seam, cached by bundle ID

    @Test func appIconsResolveThroughOneSeamOffMainAndAreCached() {
        let original = IslandAppIcon.resolver
        let originalRunner = IslandAppIcon.runner
        defer {
            IslandAppIcon.resolver = original
            IslandAppIcon.runner = originalRunner
            IslandAppIcon.reset()
        }
        IslandAppIcon.reset()
        let calls = CallCounter()
        IslandAppIcon.resolver = { id in
            calls.add(id)
            return .init(image: id == "test.app" ? NSImage(size: NSSize(width: 4, height: 4)) : nil)
        }
        var scheduledOffMain = 0
        IslandAppIcon.runner = { work, done in
            scheduledOffMain += 1
            done(work())                                                    // inline: no thread, no sleeping
        }
        IslandAppIcon.prefetch("test.app")
        IslandAppIcon.prefetch("test.app")                                  // cached: no second lookup
        IslandAppIcon.prefetch("missing.app")
        #expect(scheduledOffMain == 2)
        #expect(calls.ids == ["test.app", "missing.app"])
        #expect(IslandAppIcon.image(for: "test.app") != nil)
        #expect(IslandAppIcon.image(for: "missing.app") == nil)             // a miss is cached too
        #expect(calls.ids.count == 2)
        for n in 0..<(IslandAppIcon.capacity + 3) { IslandAppIcon.prefetch("app.\(n)") }
        #expect(IslandAppIcon.cachedCount <= IslandAppIcon.capacity)
    }

    // MARK: PR 4 (c): what VoiceOver reads

    @Test func voiceOverReadsTheValueNotJustTheName() {
        func face(_ readout: ActivityReadout, subtitle: String? = nil, mark: IslandLevelMark? = nil) -> IslandFace {
            var f = IslandFace(Activity(id: "audio.volume", kind: .audio, lifetime: .ongoing,
                                        glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"), readout: readout,
                                        title: "Volume", subtitle: subtitle))
            f.levelMark = mark
            return f
        }
        #expect(face(.level(0.62), subtitle: "62%", mark: .up).spokenSummary == "Volume, 62 percent, rising")
        #expect(face(.level(0), subtitle: "Muted").spokenSummary == "Volume, Muted")
        #expect(face(.level(1), subtitle: "100%", mark: .max).spokenSummary == "Volume, 100 percent, maximum")
        #expect(face(.text("No level")).spokenSummary == "Volume, No level")
        #expect(face(.none).spokenSummary == "Volume")
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var ids: [String] { lock.withLock { stored } }
    func add(_ id: String) { lock.withLock { stored.append(id) } }
}
