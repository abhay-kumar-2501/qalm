import AppKit
import CoreGraphics
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// Pixel-exact notch fit (F1 to F3), charging events (G7), always black (G8), displays and
/// system states (H1, H4), the app-icon seam and what VoiceOver reads. Fakes only.
@MainActor @Suite(.serialized) struct IslandSweepTests {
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
                                                     rightArea: right))
        return (info, frame, (m.left, m.left + m.notchWidth))
    }

    // MARK: F1: the cutout, via NotchMetrics (the one place that snaps)

    @Test(arguments: modes) func theCutoutIsOnThePixelGridNeverPastTheRealOneAndWithinAPixel(m: Mode) throws {
        let (info, frame, raw) = try notch(m)
        #expect(info.rect.minX == raw.min && info.rect.maxX == raw.max, "QalmCore keeps the raw values")
        let metrics = NotchMetrics(notch: info, frame: frame, bandHeight: m.safeTop + 1, scale: m.scale)
        let r = metrics.rect
        #expect(r.maxY == frame.maxY, "top edge is the display's y = 0")
        #expect(r.minX >= raw.min - 1e-9 && r.maxX <= raw.max + 1e-9, "never past the cutout")
        #expect(r.minX - raw.min <= 1 / m.scale + 1e-9 && raw.max - r.maxX <= 1 / m.scale + 1e-9, "within 1 px")
        for edge in [r.minX, r.maxX, r.height] {
            let pixels = edge * m.scale
            #expect(abs(pixels - pixels.rounded()) < 1e-9, "\(edge) is on a device pixel")
        }
        #expect(r.height == m.safeTop)
    }

    // MARK: F2: every form hangs flush from the top, as tall as the notch, with no gap or overlap

    @Test(arguments: modes) func everyFormIsFlushWithTheTopAndTheBezelAndMirrored(m: Mode) throws {
        let (info, frame, _) = try notch(m)
        let screen = IslandScreen(id: 1, frame: frame,
                                  visibleFrame: CGRect(x: 0, y: 0, width: m.width, height: m.height - m.safeTop - 1),
                                  notch: info, isBuiltIn: true, isMain: true, scale: m.scale)
        let geometry = IslandGeometry(screen: screen)
        let notch = try #require(geometry.notch)                         // the pixel-aligned cutout
        let tolerance = 0.5 / m.scale
        // Real Mac: the notch is safeAreaInsets.top (32) and the menu bar band one point more (33);
        // the wing is the notch's height, never the band's or a legacy bar thickness.
        #expect(notch.height == m.safeTop)
        #expect(geometry.bandHeight == m.safeTop + 1)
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
                if wings.strip == 0 { #expect(rect.height == m.safeTop, "\(mode)") }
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

    @Test(arguments: [ColorScheme.light, .dark]) func theIslandIsBlackWhateverTheAppearance(scheme: ColorScheme) throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let mode = IslandMode.expanded(height: 160)
        let spec = geometry.shape(for: mode)
        let display = IslandDisplayModel(content: IslandContentModel(), screen: defaultBuiltIn)
        display.mode = mode
        let view = IslandView(display: display, stage: IslandStage(mode: mode, shape: spec, shown: true))
            .frame(width: spec.size.width, height: spec.size.height, alignment: .top)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixel = [UInt8](repeating: 255, count: 4)
        let ok = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // A point inside the body near its bottom-left, away from the notch row's content.
            context.draw(image, in: CGRect(x: -40, y: -12, width: image.width, height: image.height))
            return true
        }
        #expect(ok)
        #expect(Array(pixel) == [0, 0, 0, 255], "\(scheme): \(pixel)")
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
        #expect(scheduledOffMain >= 2)
        #expect(calls.ids.filter { $0 == "test.app" || $0 == "missing.app" } == ["test.app", "missing.app"])
        #expect(IslandAppIcon.image(for: "test.app") != nil)
        #expect(IslandAppIcon.image(for: "missing.app") == nil)             // a miss is cached too
        #expect(calls.ids.filter { $0 == "test.app" }.count == 1)
        for n in 0..<(IslandAppIcon.capacity + 3) { IslandAppIcon.prefetch("app.\(n)") }
        #expect(IslandAppIcon.cachedCount <= IslandAppIcon.capacity)
    }

    @Test func aLookupNeverRunsOnTheMainThread() async {
        let original = IslandAppIcon.resolver
        defer { IslandAppIcon.resolver = original; IslandAppIcon.reset() }
        IslandAppIcon.reset()
        let threads = ThreadLog()
        IslandAppIcon.resolver = { id in
            if id == "thread.app" { threads.add(Thread.isMainThread) }
            return .init(image: id == "thread.app" ? NSImage(size: NSSize(width: 4, height: 4)) : nil)
        }
        let before = IslandAppIcon.updates.version
        #expect(IslandAppIcon.image(for: "thread.app") == nil)               // a miss answers at once
        #expect(IslandAppIcon.state(for: "thread.app").isLoading)
        // The real runner does the lookup; wait for its result to be published (yielding, not sleeping).
        var spins = 0
        while IslandAppIcon.image(for: "thread.app") == nil, spins < 2_000_000 { spins += 1; await Task.yield() }
        #expect(IslandAppIcon.updates.version > before)                      // published
        #expect(IslandAppIcon.image(for: "thread.app") != nil)
        #expect(threads.values == [false])                                   // resolved once, never on main
    }

    @Test func aMissNeverResolvesSynchronouslyAndTheResultIsPublished() {
        let original = IslandAppIcon.resolver, originalRunner = IslandAppIcon.runner
        defer { IslandAppIcon.resolver = original; IslandAppIcon.runner = originalRunner; IslandAppIcon.reset() }
        IslandAppIcon.reset()
        let calls = CallCounter()
        IslandAppIcon.resolver = { id in calls.add(id); return .init(image: NSImage(size: NSSize(width: 4, height: 4))) }
        var queued: [() -> Void] = []
        IslandAppIcon.runner = { work, done in queued.append { done(work()) } }
        let before = IslandAppIcon.updates.version
        #expect(IslandAppIcon.image(for: "late.app") == nil)
        #expect(IslandAppIcon.image(for: "late.app") == nil)                // still on its way: asked once
        #expect(!calls.ids.contains("late.app"))                            // nothing resolved on this thread
        #expect(!queued.isEmpty)
        queued.forEach { $0() }
        #expect(IslandAppIcon.updates.version > before)
        #expect(IslandAppIcon.image(for: "late.app") != nil)
    }

    @Test func thePlaceholderIsExactlyTheIconsSize() throws {
        for side in [IslandSymbolView.side(IslandConstants.wingFontSize), IslandSymbolView.coverSide(IslandConstants.wingFontSize), 18] {
            let placeholder = ImageRenderer(content: IslandIconPlaceholder(side: side))
            let icon = ImageRenderer(content: Image(nsImage: NSImage(size: NSSize(width: 8, height: 8)))
                .resizable().aspectRatio(contentMode: .fit).frame(width: side, height: side))
            #expect(try #require(placeholder.nsImage).size == (try #require(icon.nsImage).size))
            #expect(try #require(placeholder.nsImage).size == CGSize(width: side, height: side))
        }
    }

    @Test func launchNotificationsPrefetchTheAppsIcon() throws {
        let original = IslandAppIcon.resolver, originalRunner = IslandAppIcon.runner
        defer { IslandAppIcon.resolver = original; IslandAppIcon.runner = originalRunner; IslandAppIcon.reset() }
        IslandAppIcon.reset()
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        let calls = CallCounter()
        IslandAppIcon.runner = { work, done in done(work()) }
        IslandAppIcon.resolver = { id in calls.add(id); return .init(image: nil) }
        let center = NotificationCenter()
        let token = IslandAppIcon.observeLaunches(center: center)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            center.post(name: name, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: app])
        }
        #expect(calls.ids.filter { $0 == "com.apple.finder" }.count == 1)   // once: the second finds it cached
        withExtendedLifetime(token) {}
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

private final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Bool] = []
    var values: [Bool] { lock.withLock { stored } }
    func add(_ onMain: Bool) { lock.withLock { stored.append(onMain) } }
}
