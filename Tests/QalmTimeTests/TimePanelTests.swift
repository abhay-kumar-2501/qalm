import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmTime

/// Draws a SwiftUI view offscreen in a borderless window (`cacheDisplay`), as the Telemetry
/// render tests do; the sweep layers are drawn at their current (fixed) pose.
@MainActor func renderOffscreen<V: View>(_ view: V, size: CGSize, dark: Bool = false, scale: CGFloat = 1) -> NSBitmapImageRep? {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
}


@MainActor @Suite struct TimePanelTests {
    // MARK: Entry points

    @Test func hotkeyIsDeclaredWithoutADefaultBinding() throws {
        let h = TimeHarness()
        let descriptor = try #require(h.hotkeys.declared.first { $0.id == "time.panel" })
        #expect(descriptor.defaultCombo == nil)
        #expect(descriptor.title == "Plan & Time")
        #expect(descriptor.feature == .time)
    }

    @Test func theWindowTitleIsPlanAndTime() throws {
        let h = TimeHarness()
        h.feature.panel.show()
        defer { h.feature.panel.close() }
        #expect(h.feature.panel.panel?.title == "Plan & Time")
    }

    @Test func copyStaysOnThisMacAndIsMarkedAsQalms() {
        let h = TimeHarness()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("qalm.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        h.feature.panel.pasteboard = pasteboard
        h.feature.panel.copy("12:34")
        #expect(pasteboard.string(forType: .string) == "12:34")
        #expect(h.context.pasteboardGuard.isOwnWrite(changeCount: pasteboard.changeCount))
        #expect(!(pasteboard.types ?? []).contains(LocalPasteboard.transientType))
    }

    @Test func panelOpensAndClosesWithItsSubscriptions() throws {
        let h = TimeHarness()
        let panel = h.feature.panel
        #expect(h.controller.changeObserverCount == 0)
        #expect(h.center.visibleSurfaces.isEmpty)
        panel.show()
        #expect(panel.isVisible)
        #expect(h.controller.changeObserverCount == 1)
        #expect(h.center.visibleSurfaces == [.timer])
        let frame = try #require(panel.panel?.frame)
        #expect(frame.width == 760 && frame.height == 540)
        #expect(panel.panel?.closesOnResignKey == false)
        #expect(panel.panel?.contentMinSize == NSSize(width: 680, height: 500))
        panel.close()
        #expect(!panel.isVisible)
        #expect(panel.model == nil)
        #expect(panel.panel == nil)
        #expect(h.controller.changeObserverCount == 0)
        #expect(h.center.visibleSurfaces.isEmpty)
    }

    @Test func hotkeyHandlerTogglesThePanel() throws {
        let h = TimeHarness()
        let toggle = try #require(h.hotkeys.handlers["time.panel"])
        toggle()
        #expect(h.feature.panel.isVisible == true)
        // The hotkey closes the panel only when it is key, on the active Space and uncovered
        // (FloatingPanelExitTests covers that); a panel the user is not looking at — as here, in
        // a test process that never owns the keys — is brought back, not closed.
        let panel = try #require(h.feature.panel.panel)
        let isFront = panel.isKeyWindow && panel.isOnActiveSpace && panel.occlusionState.contains(.visible)
        toggle()
        #expect(h.feature.panel.isVisible == !isFront)
        h.feature.panel.close()
        #expect(h.feature.panel.isVisible == false)
    }

    @Test func activityFollowsTheScreenLock() throws {
        let h = TimeHarness()
        let panel = h.feature.panel
        panel.show(tab: .stopwatch)
        let model = try #require(panel.model)
        #expect(model.tab == .stopwatch)
        h.power.isScreenAsleepOrLocked = true
        h.power.fire()
        #expect(model.isActive == false)
        h.power.isLowPowerMode = true
        h.power.fire()
        #expect(model.lowPower)
        panel.close()
        #expect(model.isActive == false)
        #expect(!model.isAttached)
    }

    @Test func stoppingTheFeatureClosesThePanel() throws {
        let h = TimeHarness()
        h.feature.panel.show()
        h.feature.stop()
        #expect(!h.feature.panel.isVisible)
        #expect(h.feature.panel.model == nil)
        #expect(h.center.visibleSurfaces.isEmpty)
    }

    // MARK: Model

    @Test func tabIsRememberedInSettings() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        #expect(model.tab == .timers)
        model.tab = .focus
        #expect(h.settings.get(.timePanelTab) == "focus")
        #expect(TimePanelModel(controller: h.controller).tab == .focus)
        h.settings.set(.timePanelTab, "nonsense")
        #expect(TimePanelModel(controller: h.controller).tab == .timers)
    }

    @Test func entryRowParsesLikeTheCommandBar() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        model.entryText = "7m tea"
        model.startEntry()
        #expect(model.entryText == "")
        #expect(model.book.timers.map(\.name) == ["tea"])
        #expect(model.book.timers.first?.total == 420)
        #expect(model.selectedTimer?.name == "tea")
        #expect(model.recents == [420])
        model.entryText = "soon"
        model.startEntry()
        #expect(model.entryError == DurationError.unrecognized.message)
        model.entryText = "soonish"
        #expect(model.entryError == nil)
        model.detach()
    }

    @Test func presetsDoNotBecomeRecentsAndFullBookErrors() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        for _ in 0..<5 { model.startPreset(minutes: 5) }
        #expect(model.recents.isEmpty)
        model.startPreset(minutes: 1)
        #expect(model.entryError == TimeError.tooMany.message)
        model.detach()
    }

    @Test func dialSetterStartsWhenNoTimerExists() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        model.setterMinutes = 12
        model.startEntry()                                // empty field: the dial's length
        #expect(model.book.timers.first?.total == 720)
        model.setterMinutes = 0
        model.cancelSelected()
        model.startSetter()
        #expect(model.book.timers.isEmpty)
        model.detach()
    }

    @Test func selectedTimerActions() throws {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        model.startPreset(minutes: 5)
        model.startPreset(minutes: 10)
        let first = try #require(model.book.timers.first)
        model.select(first.id)
        model.togglePauseSelected()
        #expect(model.selectedTimer?.isPaused == true)
        model.addMinuteSelected()
        #expect(model.selectedTimer?.total == 360)
        model.cancelSelected()
        #expect(model.book.timers.count == 1)
        #expect(model.selectedTimer?.total == 600)       // falls back to the first timer
        model.detach()
    }

    @Test func stopwatchLapsAndCopy() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        var copied: [String] = []
        model.copy = { copied.append($0) }
        model.attach()
        model.copyLaps()
        #expect(copied.isEmpty)
        model.toggleStopwatch()
        h.advance(10)
        model.lapOrReset()
        h.advance(5)
        model.lapOrReset()
        #expect(model.book.stopwatch?.laps == [10, 15])
        model.copyLaps()
        #expect(copied == ["Lap\tLap time\tTotal\n1\t00:10.00\t00:10.00\n2\t00:05.00\t00:15.00"])
        model.toggleStopwatch()
        model.lapOrReset()                                // paused: Reset
        #expect(model.book.stopwatch == nil)
        #expect(model.stopwatchPrecision == .milliseconds(10))
        model.lowPower = true
        #expect(model.stopwatchPrecision == .seconds(1))
        model.detach()
    }

    @Test func focusStatsFollowTheLedger() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        model.tab = .focus
        model.startFocus()
        h.advanceAndFire(1500)
        #expect(model.stats.todayCompleted == 1)
        #expect(model.stats.todaySeconds == 1500)
        model.setPomodoroValue(.pomodoroFocusMinutes, 50)
        #expect(model.pomodoroConfig.focusMinutes == 50)
        #expect(model.footerContext == "Short break, session 1 of 4")
        model.detach()
    }

    @Test func footerContextPerTab() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        #expect(model.footerContext == "No timers")
        model.tab = .stopwatch
        #expect(model.footerContext == "Stopwatch reset")
        model.tab = .focus
        #expect(model.footerContext == "Focus is off")
        model.tab = .schedule
        #expect(model.footerContext == "Calendar access not asked yet")
    }

    // MARK: Schedule

    private func event(_ id: String, in seconds: Double, h: TimeHarness, length: Double = 1800) -> CalendarEvent {
        let start = h.clock.now.addingTimeInterval(seconds)
        return CalendarEvent(id: id, title: id, start: start, end: start.addingTimeInterval(length), colorHex: "#3366FF")
    }

    @Test func scheduleNotDeterminedTouchesNoCalendar() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        model.setScheduleVisible(true)
        #expect(model.scheduleAccess == .notDetermined)
        #expect(!h.calendar.wasTouched)
        #expect(!model.holdsCalendarObserver)
        model.requestCalendarAccess()
        #expect(h.permissions.requests == [.calendar])
        h.permissions.answer(.calendar, .granted)
        #expect(model.scheduleAccess == .granted)
        #expect(model.holdsCalendarObserver)
        model.setScheduleVisible(false)
    }

    @Test func scheduleDeniedOffersPrivacySettings() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .denied
        let model = TimePanelModel(controller: h.controller)
        model.setScheduleVisible(true)
        #expect(model.scheduleAccess == .denied)
        #expect(!h.calendar.wasTouched)
        model.openPrivacySettings()
        #expect(h.permissions.openedSettings == [.calendar])
        model.setScheduleVisible(false)
    }

    @Test func scheduleGrantedHoldsTheStoreObserverOnlyWhileVisible() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.events = [event("standup", in: 600, h: h), event("now", in: -300, h: h),
                             event("tomorrow", in: 86_400, h: h)]
        let model = TimePanelModel(controller: h.controller)
        #expect(h.calendar.activeObservers == 0)
        model.setScheduleVisible(true)
        #expect(h.calendar.activeObservers == 1)
        #expect(h.permissions.observerCount >= 1)
        #expect(model.events.map(\.id) == ["now", "standup", "tomorrow"])
        #expect(model.upNext?.id == "now")
        #expect(model.agenda.map(\.title) == ["Today", "Tomorrow"])
        h.calendar.events.append(event("later", in: 3600, h: h))
        h.calendar.storeChanged()
        #expect(model.events.map(\.id) == ["now", "standup", "later", "tomorrow"])
        model.setScheduleVisible(false)
        #expect(h.calendar.activeObservers == 0)
        #expect(h.permissions.observerCount == 0)
    }

    @Test func scheduleObserverIsDroppedWithThePanel() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timePanelTab, "schedule")
        let panel = h.feature.panel
        panel.show()
        #expect(h.calendar.activeObservers == 1)
        panel.close()
        #expect(h.calendar.activeObservers == 0)
    }

    @Test func islandToggleMirrorsTheSetting() {
        let h = TimeHarness()
        let model = TimePanelModel(controller: h.controller)
        #expect(!model.calendarActivityOn)
        model.calendarActivityOn = true
        #expect(h.settings.get(.timeCalendarActivity))
    }

    // MARK: Smoke renders

    @Test func panelRendersEveryTabInItsStates() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.events = [event("standup", in: 600, h: h)]
        let model = TimePanelModel(controller: h.controller)
        model.attach()
        for tab in TimePanelTab.allCases {
            model.tab = tab
            let rep = try #require(renderOffscreen(TimePanelView(model: model), size: TimePanelView.panelSize))
            #expect(rep.pixelsWide == 760)
        }
        // With content in every tab.
        model.startPreset(minutes: 25)
        model.toggleStopwatch()
        h.advance(3)
        model.lap()
        model.startFocus()
        for tab in TimePanelTab.allCases {
            model.tab = tab
            #expect(renderOffscreen(TimePanelView(model: model), size: TimePanelView.panelSize, dark: true) != nil)
        }
        model.detach()
    }
}
