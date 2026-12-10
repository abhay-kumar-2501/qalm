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
        var frames: [CGRect] = []
        var x: CGFloat = 10
        for _ in 0..<count {
            if x + width > notchMinX - 4, x < notchMaxX { x = notchMaxX + 8 }
            frames.append(CGRect(x: x, y: 0, width: width, height: 24))
            x += width + 4
        }
        return IslandMenuTitles(frames: frames)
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
    static func check(menus: IslandMenuTitles?, trusted: Bool = true, activity: Activity?, readout: Bool,
                      state: State, label: String) {
        let h = IslandHarness(autoBezel: state == .event)
        h.settings.set(.islandExpandOn, state == .hover ? .hover : .click)
        h.system.accessibilityTrusted = trusted
        h.system.menuEdge = menus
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
        let name = "\(label) \(state) \(activity?.id ?? "idle") readout \(readout): \(mode)"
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
                _ = gate.wait(timeout: .now() + 30)
                return [Self.statusWindow(pid: 400, x: 1400)]
            },
            bundleID: { _ in "com.apple.controlcenter" }, autoHidesMenuBar: { false })
        let reader = IslandWindowListReader(reads: reads, background: .serial("qalm.test.windows"),
                                            center: NotificationCenter(), distributed: NotificationCenter(),
                                            workspace: NotificationCenter())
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
            _ = gate.wait(timeout: .now() + 30)                  // a slow Info.plist read
            return IslandBundleInfo(bundleID: "com.example.player", name: "Player", category: "public.app-category.music")
        }
        func runningName(bundleID: String) -> String? { nil }
        func isBrowser(appPath: String) -> Bool { false }
        func startTime(pid: Int32) -> UInt64? { 1 }
        func audioProcesses() -> [IslandAudioProcess]? {
            _ = gate.wait(timeout: .now() + 30)                  // a stalled coreaudiod
            return [IslandAudioProcess(pid: 501, bundleID: "com.example.player", input: false, output: true)]
        }
        @MainActor func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? { nil }
    }

    @Test func aStuckCoreAudioOrBundleReadNeverBlocksMain() async {
        let system = StuckAppSystem()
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
}
