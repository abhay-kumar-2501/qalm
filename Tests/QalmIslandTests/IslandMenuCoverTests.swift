import AppKit
import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Two rectangles share some area (touching edges do not count).
func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
    let overlap = a.intersection(b)
    return !overlap.isNull && overlap.width > 0 && overlap.height > 0
}

/// The owner's top complaint: the wings covered the frontmost app's menus ("Window", "Help").
/// The Island reads every menu title (Accessibility, off the main thread) and keeps every shape
/// beside the notch clear of them, both sides equally, down to the notch alone; menus it cannot
/// read count as reaching the notch. All on the fake system: no real screen, no real menus.
@MainActor @Suite struct IslandMenuCoverTests {
    /// The 1470 pt MacBook Air of the harness: notch 646 to 825.
    static let notchMinX: CGFloat = 646
    static let notchMaxX: CGFloat = 825

    /// `count` menu titles laid out as macOS does on the notched display: 56 pt titles from x 10,
    /// and a title that would reach into the notch is put right of it.
    static func menus(count: Int, width: CGFloat = 56) -> IslandMenuTitles {
        layout(Array(repeating: width, count: count))
    }

    /// Titles of the given widths laid out the same way.
    static func layout(_ widths: [CGFloat]) -> IslandMenuTitles {
        var frames: [CGRect] = []
        var x: CGFloat = 10
        for width in widths {
            if x + width > notchMinX - 4, x < notchMaxX { x = notchMaxX + 8 }
            frames.append(CGRect(x: x, y: 0, width: width, height: 24))
            x += width + 4
        }
        return IslandMenuTitles(frames: frames)
    }

    /// `count` third-party status items packed leftward from Control Center toward the notch.
    static func statusItems(count: Int) -> [IslandWindowInfo] {
        (0..<count).map { i in
            IslandWindowInfo(number: 800 + i, layer: 25, bounds: CGRect(x: 1400 - 34 * CGFloat(i + 1), y: 0, width: 30, height: 24),
                             ownerPID: 400, ownerName: "Control Center", name: "Item-\(i)", ownerBundleID: "com.apple.controlcenter")
        }
    }

    static let activities: [Activity?] = [
        nil,
        IslandNeverCoverTests.music,
        islandActivity("keepAwake.active", .keepAwake, .ongoing, readout: .text("1:00")),
        islandActivity("timer.running.tea", .timer, .ongoing, readout: .text("4:12")),
        Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 10),
                 glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("96 W"), title: "Charger"),
    ]

    enum State: CaseIterable { case settled, event, hover, click, card }

    /// One run: the shape after `state`, checked symmetric and clear of every menu title (and,
    /// with the menus unread, of everything left or right of the notch inside the menu bar).
    static func check(menus: IslandMenuTitles?, trusted: Bool = true, autoHide: Bool = false,
                      items: [IslandWindowInfo] = [], activity: Activity?, readout: Bool,
                      state: State, label: String) {
        let h = IslandHarness(autoBezel: state == .event)
        h.settings.set(.islandExpandOn, state == .hover ? .hover : .click)
        h.system.accessibilityTrusted = trusted
        h.system.menuEdge = menus
        h.system.menuBarAutoHides = autoHide
        h.system.windows += items
        let controller = h.makeController()
        controller.start()
        if readout { controller.fallbackText = "21.6W 41°C 82%" }
        if let activity { h.activities.post(activity) }
        let surface = h.surfaces.live[0]
        switch state {
        case .settled: h.scheduler.advance(by: IslandConstants.bezelSeconds + 0.1)
        case .event: break
        case .hover:
            surface.events.entered()
            h.scheduler.advance(by: IslandConstants.hoverDwell)
        case .click: surface.events.clicked()
        case .card: surface.openCard()
        }
        let geometry = surface.display.geometry
        let mode = surface.display.mode
        let name = "\(label) \(state) \(activity?.id ?? "idle") readout \(readout) auto-hide \(autoHide): \(mode)"
        expectSymmetric(mode, geometry, name)
        expectNeverCovers(mode, geometry, windows: h.system.windows, primaryHeight: h.system.primaryScreenHeight,
                          eventBar: state == .event && mode.isBezel, menus: trusted ? menus : nil, name)
        if case .wings(let wings) = mode { #expect(wings.side >= IslandPlanner.liveWingMinimum || readout || activity == nil, "\(name)") }
        if !trusted || menus == nil, let notch = geometry.notch {
            for part in geometry.visibleRects(for: mode) where overlaps(part, geometry.band) {
                #expect(part.minX >= notch.minX - 0.5 && part.maxX <= notch.maxX + 0.5, "\(name): past the notch, menus unread")
            }
        }
        controller.stop()
    }

    @Test func menusReachingTheNotchShrinkEveryShapeEquallyOrLeaveTheNotch() {
        for count in 1...16 {
            for activity in Self.activities {
                for state in State.allCases {
                    Self.check(menus: Self.menus(count: count), activity: activity, readout: count % 2 == 0,
                               state: state, label: "\(count) menus")
                }
            }
        }
    }

    @Test func withoutAccessibilityNothingReachesPastTheNotchInTheMenuBar() {
        for activity in Self.activities {
            for state in State.allCases {
                for readout in [false, true] {
                    Self.check(menus: Self.menus(count: 3), trusted: false, activity: activity, readout: readout,
                               state: state, label: "no Accessibility")
                    Self.check(menus: nil, activity: activity, readout: readout, state: state, label: "failed read")
                }
            }
        }
    }

    /// The wings follow the menus of whichever app is frontmost: a short-menu app widens them, a
    /// long-menu app shrinks them to the notch, and an app whose menus are still being read shows
    /// nothing beside the notch until they are (a switch back uses the titles read before).
    @Test func activatingAnotherAppReadsItsMenusAndWidensOrShrinks() {
        let h = IslandHarness()
        let short = Self.menus(count: 4)
        let long = Self.menus(count: 13)
        h.system.menuEdge = short
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        let surface = h.surfaces.live[0]
        let wide = liveWingWidth(surface.display.mode)
        #expect(wide != nil, "\(surface.display.mode)")

        h.system.holdMenuReads = true
        h.system.frontmostPID = 88
        h.system.menuEdge = long
        let reads = h.system.menuReads
        h.system.send(.appActivated)
        #expect(h.system.menuReads == reads + 1)                     // read again on activation
        #expect(surface.display.mode == .closed, "unread menus: \(surface.display.mode)")
        h.system.releaseMenuReads()
        #expect(surface.display.mode == .closed, "long menus: \(surface.display.mode)")

        h.system.frontmostPID = 77
        h.system.menuEdge = short
        h.system.send(.appActivated)
        #expect(liveWingWidth(surface.display.mode) == wide, "back, before the read: \(surface.display.mode)")
        h.system.releaseMenuReads()
        #expect(liveWingWidth(surface.display.mode) == wide, "back: \(surface.display.mode)")
        controller.stop()
    }

    /// Screens, Spaces and a menu closing (the app may have changed its menu bar) re-read the
    /// menus; nothing polls them.
    @Test func theMenusAreReadOnEventsOnly() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        var reads = h.system.menuReads
        h.scheduler.advance(by: IslandConstants.liveRecheckInterval * 5)
        #expect(h.system.menuReads == reads)                         // the fallback re-check reads windows only
        for event in [IslandSystemEvent.screensChanged, .spaceChanged, .menuTracking(false)] {
            reads = h.system.menuReads
            h.system.send(event)
            #expect(h.system.menuReads == reads + 1, "\(event)")
        }
        // The menus grew past the notch while a menu was open: the wings give way at its end.
        h.system.menuEdge = Self.menus(count: 13)
        h.system.send(.menuTracking(true))
        h.system.send(.menuTracking(false))
        #expect(h.surfaces.live[0].display.mode == .closed, "\(h.surfaces.live[0].display.mode)")
        controller.stop()
    }

    /// Hover entering the Island over and over reads the window list at most once per
    /// `openReadInterval`; a click always reads first.
    @Test func hoverEnteringReadsAtMostOncePerInterval() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.scheduler.advance(by: 1)
        let surface = h.surfaces.live[0]
        let reads = h.system.windowReads
        for _ in 0..<20 {
            surface.events.entered()
            surface.events.exited()
            h.scheduler.advance(by: 0.01)
        }
        #expect(h.system.windowReads == reads + 1)
        surface.events.clicked()
        #expect(h.system.windowReads == reads + 2)
        controller.stop()
    }
}

/// The acceptance scenario matrix (H2, H3, H4) on the fake system: every case checks the shape
/// symmetric and clear of the menu titles, status items and privacy indicators it can see.
@MainActor @Suite struct IslandScenarioMatrixTests {
    typealias M = IslandMenuCoverTests

    // MARK: H2 menu bar

    /// Xcode's menus on a 14-inch display: "Window" and "Help" sit right of the notch. No shape in
    /// any state covers them; both sides shrink equally, down to the notch alone.
    static let xcode = M.layout([30, 48, 36, 38, 42, 38, 66, 52, 62, 54, 70, 62, 44])
    /// Finder's short menus: the wings have their room.
    static let finder = M.layout([30, 50, 36, 38, 42, 28, 62, 44])

    @Test func longMenusLikeXcodesWindowAndHelpAreNeverCovered() {
        let window = Self.xcode.frames[11], help = Self.xcode.frames[12]
        #expect(window.minX > M.notchMaxX && help.minX > window.maxX)   // the fixture overflows past the notch
        for activity in M.activities {
            for state in M.State.allCases {
                M.check(menus: Self.xcode, activity: activity, readout: false, state: state, label: "Xcode")
                M.check(menus: Self.finder, activity: activity, readout: true, state: state, label: "Finder")
            }
        }
        // Finder leaves room: a live activity shows in wings of at least the minimum.
        let h = IslandHarness()
        h.system.menuEdge = Self.finder
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        #expect((liveWingWidth(h.surfaces.live[0].display.mode) ?? 0) >= IslandPlanner.liveWingMinimum)
        controller.stop()
    }

    /// Menus from the left and status items from the right crowd the notch in every mix, with
    /// the menu bar shown or auto-hidden: every shape stays symmetric and clear of both.
    @Test func menusAndStatusItemsCrowdingFromBothSidesStaySymmetric() {
        for menus in [2, 8, 11, 13] {
            for items in [0, 6, 12, 16] {
                for autoHide in [false, true] {
                    for state in M.State.allCases {
                        M.check(menus: M.menus(count: menus), autoHide: autoHide, items: M.statusItems(count: items),
                                activity: IslandNeverCoverTests.music, readout: items % 2 == 0, state: state,
                                label: "\(menus) menus \(items) items")
                    }
                }
            }
        }
    }

    /// A Space switch (Mission Control, a swipe) to an app with long menus shrinks the wings once
    /// its menus are read; a full-screen video there hides them; switching back restores them.
    @Test func spacesAndAFullScreenVideoYieldAndComeBack() {
        let h = IslandHarness()
        h.system.menuEdge = Self.finder
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        let surface = h.surfaces.live[0]
        let wide = liveWingWidth(surface.display.mode)
        #expect(wide != nil, "\(surface.display.mode)")

        h.system.frontmostPID = 88
        h.system.menuEdge = Self.xcode
        h.system.send(.spaceChanged)
        h.system.send(.appActivated)
        h.scheduler.advance(by: 0.6)
        #expect(surface.display.mode == .closed, "Xcode's Space: \(surface.display.mode)")

        // A video goes full screen on that Space: the window fills the display, menu bar band too.
        let menuBar = h.system.windows
        h.system.windows = [IslandWindowInfo(number: 43, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                             ownerPID: 88, ownerName: "Safari")]
        h.system.focusedWindowFullScreen = true
        h.system.send(.spaceChanged)
        h.scheduler.advance(by: 0.6)
        #expect(surface.last?.visible == false, "full-screen video: \(String(describing: surface.last))")

        h.system.windows = menuBar
        h.system.focusedWindowFullScreen = false
        h.system.frontmostPID = 77
        h.system.menuEdge = Self.finder
        h.system.send(.spaceChanged)
        h.system.send(.appActivated)
        h.scheduler.advance(by: 0.6)
        #expect(surface.last?.visible == true)
        #expect(liveWingWidth(surface.display.mode) == wide, "back: \(surface.display.mode)")
        controller.stop()
    }

    // MARK: H3 privacy indicators

    enum Indicator: CaseIterable { case mic, camera, screenRecording, location }

    static func window(_ indicator: Indicator, x: CGFloat) -> IslandWindowInfo {
        let name = switch indicator {
        case .mic, .camera: "AudioVideoModule"
        case .screenRecording: "ScreenRecording"
        case .location: "Location"
        }
        return IslandWindowInfo(number: 700, layer: 25, bounds: CGRect(x: x, y: 0, width: 36, height: 24), ownerPID: 400,
                                ownerName: "Control Center", name: name, ownerBundleID: "com.apple.controlcenter")
    }

    /// The mic and camera come with qalm's own privacy activity (an event); screen recording and
    /// location come with none.
    static func activity(_ indicator: Indicator) -> Activity? {
        switch indicator {
        case .mic: IslandPrivacyIndicatorTests.mic
        case .camera: Activity(id: "privacy.camera", kind: .privacy, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "video.fill"),
                               readout: .text("Live"), title: "Camera", subtitle: "FaceTime")
        case .screenRecording, .location: nil
        }
    }

    /// Each indicator appears beside the notch, mid-bar or far right, and goes away again, while
    /// the Island is settled in wings, in the event bar, the hover bar, the clicked bar or the
    /// card. With an event (mic, camera) no frame after it covers the indicator; without one
    /// (screen recording, location) the shape is clear within one `liveRecheckInterval` (the
    /// off-main fallback read). Gone again, a settled shape gets its room back.
    @Test func everyIndicatorAppearingAndGoingInEveryFormIsNeverCovered() {
        for indicator in Indicator.allCases {
            for x in [M.notchMaxX + 2, M.notchMaxX + 70, 1300] {
                for state in M.State.allCases {
                    for activity in [IslandNeverCoverTests.music, IslandPrivacyIndicatorTests.keepAwake] {
                        Self.run(indicator, x: x, state: state, activity: activity)
                    }
                }
            }
        }
    }

    static func run(_ indicator: Indicator, x: CGFloat, state: M.State, activity: Activity) {
        let label = "\(indicator) at \(x) \(state) \(activity.id)"
        let h = IslandHarness(autoBezel: state == .event)
        h.settings.set(.islandExpandOn, state == .hover ? .hover : .click)
        let controller = h.makeController()
        controller.start()
        h.activities.post(activity)
        let surface = h.surfaces.live[0]
        switch state {
        case .settled: h.scheduler.advance(by: IslandConstants.bezelSeconds + 0.1)
        case .event: break
        case .hover:
            surface.events.entered()
            h.scheduler.advance(by: IslandConstants.hoverDwell)
        case .click: surface.events.clicked()
        case .card: surface.openCard()
        }
        let settledMode = surface.display.mode
        func clear(_ mode: IslandMode, _ geometry: IslandGeometry, _ what: String) {
            expectSymmetric(mode, geometry, "\(label) \(what)")
            expectNeverCovers(mode, geometry, windows: h.system.windows, primaryHeight: h.system.primaryScreenHeight,
                              eventBar: state == .event && mode.isBezel, "\(label) \(what)")
        }

        let before = surface.states.count
        h.system.windows.append(Self.window(indicator, x: x))
        if let event = Self.activity(indicator) {
            h.activities.post(event)
            for frame in surface.states[before...] { clear(frame.mode, frame.geometry, "frame after the event") }
        } else {
            h.scheduler.advance(by: IslandConstants.liveRecheckInterval + 0.01)
        }
        clear(surface.display.mode, surface.display.geometry, "appeared")

        h.system.windows.removeAll { $0.number == 700 }
        if let event = Self.activity(indicator) { h.activities.end(id: event.id) }
        h.scheduler.advance(by: IslandConstants.liveRecheckInterval + 0.01)
        clear(surface.display.mode, surface.display.geometry, "gone")
        if state == .settled, Self.activity(indicator) == nil {
            #expect(surface.display.mode == settledMode, "\(label): room given back, \(surface.display.mode)")
        }
        controller.stop()
    }

    // MARK: H4 system

    /// Locked or at the login window the Island is hidden and reads nothing (no window list, no
    /// menus) whatever happens meanwhile; unlocking reads both once and shows it again.
    @Test func lockedOrAtTheLoginWindowNothingShowsAndNothingIsRead() {
        let h = IslandHarness()
        let controller = h.makeController()
        controller.start()
        h.activities.post(IslandNeverCoverTests.music)
        h.power.isScreenAsleepOrLocked = true
        let windowReads = h.system.windowReads
        let menuReads = h.system.menuReads
        h.system.frontmostPID = 55                                  // the login window comes to the front
        for event in [IslandSystemEvent.appActivated, .spaceChanged, .appsChanged, .menuTracking(false), .screensChanged] {
            h.system.send(event)
        }
        h.scheduler.advance(by: IslandConstants.liveRecheckInterval * 5)
        #expect(h.system.windowReads == windowReads)
        #expect(h.system.menuReads == menuReads)
        #expect(h.surfaces.live.allSatisfy { $0.last?.visible == false })
        h.system.frontmostPID = 77
        h.power.isScreenAsleepOrLocked = false
        #expect(h.system.windowReads > windowReads)
        #expect(h.system.menuReads == menuReads + 1)
        #expect(h.surfaces.live[0].last?.visible == true)
        controller.stop()
    }
}

/// The shared window reader: off the main thread, one read per request burst, the auto-hide
/// setting read once until it may have changed, bundle IDs cached by PID until the app quits.
@MainActor @Suite struct IslandWindowListReaderTests {
    @MainActor final class Box {
        var done = false
        var count = 0
    }

    /// A status window entry as `CGWindowListCopyWindowInfo` gives it.
    nonisolated static func statusWindow(pid: Int32, x: CGFloat) -> [String: Any] {
        [kCGWindowLayer as String: NSNumber(value: MenuBarOccupancy.statusItemLayer),
         kCGWindowBounds as String: CGRect(x: x, y: 0, width: 30, height: 24).dictionaryRepresentation,
         kCGWindowNumber as String: NSNumber(value: 1), kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowOwnerName as String: "Control Center"]
    }

    /// Counts calls from any thread.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<3000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// A stalled WindowServer: the read blocks (until the gate opens), off the main thread; the
    /// request returns at once and the last list stands until the read lands. Measured with
    /// flags, not main-queue latency (other suites share the main actor).
    @Test func aWindowReadThatBlocksForSecondsNeverBlocksMain() async {
        let gate = DispatchSemaphore(value: 0)
        let started = Counter()
        let onMain = Counter()
        let reads = IslandWindowListReader.Reads(
            windows: {
                started.add()
                if Thread.isMainThread { onMain.add() }
                gate.wait()
                return [Self.statusWindow(pid: 400, x: 1400)]
            },
            bundleID: { _ in "com.apple.controlcenter" }, autoHidesMenuBar: { false })
        let reader = IslandWindowListReader(reads: reads, background: .serial("qalm.test.windows"),
                                            center: NotificationCenter(), distributed: NotificationCenter(),
                                            workspace: NotificationCenter())
        // The stand-in read waits on the gate with no timeout (a wall-clock bound would race a
        // main actor busy with other suites); the defer releases it whatever the test does.
        defer { gate.signal(); gate.signal() }
        let box = Box()
        let asked = Date()
        reader.refresh { _ in box.done = true }
        reader.refresh()                                         // a burst: one more read after this one
        #expect(Date().timeIntervalSince(asked) < 1)            // returned while the read is stuck
        await Self.waitUntil { started.count == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(started.count == 1 && onMain.count == 0)        // stuck, and not on main
        #expect(!box.done && reader.windows.isEmpty)            // the last read stands meanwhile
        gate.signal()
        gate.signal()
        await Self.waitUntil { box.done && reader.reads == 2 && started.count == 2 }
        #expect(box.done)
        #expect(reader.windows.map(\.bounds.minX) == [1400])
        #expect(reader.reads == 2 && onMain.count == 0)
    }

    @Test func theAutoHideSettingIsReadOnceUntilItsNotificationArrives() async {
        let preference = Counter()
        let reads = IslandWindowListReader.Reads(windows: { [] }, bundleID: { _ in nil },
                                                 autoHidesMenuBar: { preference.add(); return true })
        let center = NotificationCenter()
        let distributed = NotificationCenter()
        let reader = IslandWindowListReader(reads: reads, background: .inline, center: center,
                                            distributed: distributed, workspace: NotificationCenter())
        let box = Box()
        let token = reader.observe { box.count += 1 }
        for _ in 0..<5 { reader.refresh() }
        #expect(preference.count == 1)
        #expect(reader.autoHidesMenuBar)
        #expect(box.count == 1)                                 // the setting changed once (false to true)
        distributed.post(name: Notification.Name("AppleInterfaceMenuBarHidingChangedNotification"), object: nil)
        await Self.waitUntil { preference.count == 2 }
        #expect(preference.count == 2)                          // read again, at once, off the request path
        for _ in 0..<5 { reader.refresh() }
        #expect(preference.count == 2)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await Self.waitUntil { preference.count == 3 }
        #expect(preference.count == 3)
        #expect(box.count == 1)                                 // unchanged since: no news
        token.cancel()
    }

    @Test func bundleIDsAreCachedByPIDAndDroppedWhenTheAppQuits() async {
        let lookups = Counter()
        let pid = NSRunningApplication.current.processIdentifier
        let reads = IslandWindowListReader.Reads(
            windows: { [Self.statusWindow(pid: pid, x: 1300), Self.statusWindow(pid: pid, x: 1350)] },
            bundleID: { _ in lookups.add(); return "dev.qalm.test" }, autoHidesMenuBar: { false })
        let workspace = NotificationCenter()
        let reader = IslandWindowListReader(reads: reads, background: .inline, center: NotificationCenter(),
                                            distributed: NotificationCenter(), workspace: workspace)
        reader.refresh()
        reader.refresh()
        #expect(lookups.count == 1)
        #expect(reader.windows.allSatisfy { $0.ownerBundleID == "dev.qalm.test" })
        workspace.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                       userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        try? await Task.sleep(for: .milliseconds(50))            // let the notification land
        reader.refresh()
        #expect(lookups.count == 2)
    }
}

/// The app directory's Core Audio and LaunchServices reads run off the main thread: a stuck read
/// never holds main, the last answer stands meanwhile, and the sources hear when it lands.
@MainActor @Suite struct IslandAppDirectoryOffMainTests {
    /// Core Audio's process list behind a gate (a stalled coreaudiod), one app.
    final class StuckAppSystem: IslandAppSystem, @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        func process(pid: Int32) -> IslandRunningProcess? {
            IslandRunningProcess(pid: pid, bundleID: "com.example.player", bundlePath: "/Applications/Player.app",
                                 executablePath: "/Applications/Player.app/Contents/MacOS/Player", localizedName: "Player")
        }
        func parentPID(of pid: Int32) -> Int32? { nil }
        func appPath(bundleID: String) -> String? { "/Applications/Player.app" }
        func bundleInfo(atPath path: String) -> IslandBundleInfo? {
            gate.wait()                  // a slow Info.plist read
            return IslandBundleInfo(bundleID: "com.example.player", name: "Player", category: "public.app-category.music")
        }
        func runningName(bundleID: String) -> String? { nil }
        func isBrowser(appPath: String) -> Bool { false }
        func startTime(pid: Int32) -> UInt64? { 1 }
        func audioProcesses() -> [IslandAudioProcess]? {
            gate.wait()                  // a stalled coreaudiod
            return [IslandAudioProcess(pid: 501, bundleID: "com.example.player", input: false, output: true)]
        }
        @MainActor func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? { nil }
    }

    @Test func aStuckCoreAudioOrBundleReadNeverBlocksMain() async {
        let system = StuckAppSystem()
        defer { system.gate.signal(); system.gate.signal() }   // never leave a read waiting
        let directory = IslandAppDirectory(system: system, background: .serial("qalm.test.apps"))
        let box = IslandWindowListReaderTests.Box()
        let token = directory.observeChanges { box.count += 1 }
        let started = Date()
        #expect(directory.audioProcesses(clients: .text("x"), date: Date(timeIntervalSinceReferenceDate: 1)).isEmpty)
        #expect(Date().timeIntervalSince(started) < 1)          // the read is stuck off main
        system.gate.signal()
        await IslandWindowListReaderTests.waitUntil { box.count == 1 }
        let processes = directory.audioProcesses(clients: .text("x"), date: Date(timeIntervalSinceReferenceDate: 1))
        #expect(processes.map(\.pid) == [501])
        // The identity: nil (never a guessed name) until the slow read lands, then the app's.
        let asked = Date()
        #expect(directory.identity(pid: 501, bundleID: "com.example.player") == nil)
        #expect(Date().timeIntervalSince(asked) < 1)
        system.gate.signal()
        await IslandWindowListReaderTests.waitUntil { box.count == 2 }
        let identity = directory.identity(pid: 501, bundleID: "com.example.player")
        #expect(identity?.name == "Player" && identity?.role == .player)
        token.cancel()
    }

    /// Records the thread of every system read; the first Core Audio read waits on a gate.
    final class RecordingAudioSystem: IslandAppSystem, @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var onMain: [Bool] = []
        private var audioReads = 0
        var reads: (audio: Int, anyOnMain: Bool) {
            lock.lock(); defer { lock.unlock() }
            return (audioReads, onMain.contains(true))
        }
        private func note() { lock.lock(); onMain.append(Thread.isMainThread); lock.unlock() }
        func process(pid: Int32) -> IslandRunningProcess? { note(); return nil }
        func parentPID(of pid: Int32) -> Int32? { note(); return nil }
        func appPath(bundleID: String) -> String? { note(); return nil }
        func bundleInfo(atPath path: String) -> IslandBundleInfo? { note(); return nil }
        func runningName(bundleID: String) -> String? { note(); return nil }
        func isBrowser(appPath: String) -> Bool { note(); return false }
        func startTime(pid: Int32) -> UInt64? { 1 }
        func audioProcesses() -> [IslandAudioProcess]? {
            note()
            lock.lock(); audioReads += 1; let first = audioReads == 1; lock.unlock()
            if first { gate.wait() }
            return [IslandAudioProcess(pid: 501, bundleID: "com.example.player", input: false, output: true)]
        }
        @MainActor func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? { nil }
    }

    /// Browser tab churn stamps `audio.clients` over and over: one Core Audio read in flight, and
    /// the burst behind it is answered by one trailing read, all off the main thread.
    @Test func aBurstOfStampsMakesAtMostTwoCoreAudioReadsAllOffMain() async {
        let system = RecordingAudioSystem()
        defer { system.gate.signal() }
        let directory = IslandAppDirectory(system: system, background: .serial("qalm.test.audio"))
        var landed = 0
        var resume: CheckedContinuation<Void, Never>?
        let token = directory.observeChanges {
            landed += 1
            if landed == 2 { resume?.resume(); resume = nil }
        }
        for n in 1...10 {
            _ = directory.audioProcesses(clients: .text("tab\(n)"), date: Date(timeIntervalSinceReferenceDate: Double(n)))
        }
        system.gate.signal()
        await withCheckedContinuation { resume = $0 }
        let latest = directory.audioProcesses(clients: .text("tab10"), date: Date(timeIntervalSinceReferenceDate: 10))
        #expect(latest.map(\.pid) == [501])
        let reads = system.reads
        #expect(reads.audio == 2)
        #expect(!reads.anyOnMain)
        token.cancel()
    }
}
