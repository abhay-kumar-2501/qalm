import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmTime

/// Renders the Plan & time panel in each tab to PNG files for design review
/// (`QALM_TIME_SNAPSHOTS=<dir> scripts/test.sh --filter TimeSnapshotRenders`). Off unless the
/// variable is set; it asserts nothing about pixels. Hands are drawn at their pose for the
/// moment of the render (offscreen, nothing animates). `scripts/render.sh --baseline` also runs
/// it, writing `baseline/time/time-<name>-<variant>.png` through the render kit.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_TIME_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct TimeSnapshotRenders {
    var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_TIME_SNAPSHOTS"] ?? ".") }

    /// A harness on the real clock, so system-driven texts and hand poses agree.
    func harness() -> TimeHarness {
        let h = TimeHarness()
        h.clock.now = Date()
        return h
    }

    func write(_ model: TimePanelModel, _ name: String, dark: Bool = false) throws {
        let view = TimePanelView(model: model)
            .environment(\.windowActivity, false)
        if !dark {
            try Render.baseline(view, id: .time, state: name, size: TimePanelView.panelSize, maxBytes: 600_000)
        }
        guard ProcessInfo.processInfo.environment["QALM_TIME_SNAPSHOTS"] != nil else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let rep = renderOffscreen(view, size: TimePanelView.panelSize, dark: dark, scale: 2),
              let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("render failed: \(name)")
            return
        }
        try png.write(to: dir.appendingPathComponent("time-\(name).png"))
    }

    @Test func renderEveryTab() throws {
        // Timers, running, with a selected timer, a paused one and a finished one.
        do {
            let h = harness()
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .timers
            _ = h.controller.startTimer(name: "Laundry", seconds: 45 * 60)
            h.clock.now = h.clock.now.addingTimeInterval(-108)
            let tea = try h.controller.startTimer(name: "Tea", seconds: 5 * 60).get()
            h.clock.now = Date()
            let bread = try h.controller.startTimer(name: "Bread", seconds: 90 * 60).get()
            h.controller.pause(bread.id)
            _ = h.controller.startTimer(name: "Stretch", seconds: 1)
            h.clock.now = h.clock.now.addingTimeInterval(2)
            h.controller.reconcile()
            h.clock.now = Date()
            h.controller.rememberDuration(7 * 60)
            h.controller.rememberDuration(20 * 60)
            model.refresh()
            model.select(tea.id)
            try write(model, "timers-running")
            try write(model, "timers-running-dark", dark: true)
            model.detach()
        }
        // Timers, empty: the dial setter.
        do {
            let h = harness()
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .timers
            model.setterMinutes = 25
            try write(model, "timers-setter")
            model.detach()
        }
        // Stopwatch with laps.
        do {
            let h = harness()
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .stopwatch
            h.clock.now = Date().addingTimeInterval(-(4 * 60 + 37.42))
            h.controller.startStopwatch()
            for split in [62.31, 58.07, 65.92, 54.4] {
                h.clock.now = h.clock.now.addingTimeInterval(split)
                h.controller.lapStopwatch()
            }
            h.clock.now = Date()
            model.refresh()
            try write(model, "stopwatch-laps")
            model.detach()
        }
        // Focus, running, with a week of history.
        do {
            let h = harness()
            var ledger = FocusLedger()
            let calendar = TimeHarness.utc
            let minutes = [50, 75, 0, 100, 25, 125, 0]
            for (offset, value) in minutes.enumerated() where value > 0 {
                let date = h.clock.now.addingTimeInterval(Double(offset - 7) * 86_400)
                for _ in 0..<(value / 25) { ledger.recordCompleted(seconds: 1500, at: date, calendar: calendar) }
            }
            ledger.recordInterrupted(seconds: 600, at: h.clock.now.addingTimeInterval(-2 * 86_400), calendar: calendar)
            ledger.recordCompleted(seconds: 1500, at: h.clock.now, calendar: calendar)
            ledger.recordCompleted(seconds: 1500, at: h.clock.now, calendar: calendar)
            ledger.recordCompleted(seconds: 1500, at: h.clock.now, calendar: calendar)
            ledger.recordInterrupted(seconds: 420, at: h.clock.now, calendar: calendar)
            h.settings.set(.timeFocusLedger, ledger)
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .focus
            h.clock.now = Date().addingTimeInterval(-2340)
            h.controller.startPomodoro()
            h.clock.now = h.clock.now.addingTimeInterval(25 * 60)
            h.controller.skipPomodoroPhase()
            h.clock.now = h.clock.now.addingTimeInterval(5 * 60)
            h.controller.skipPomodoroPhase()
            h.clock.now = Date()
            model.refresh()
            try write(model, "focus-running")
            model.detach()
        }
        // Schedule, granted, with fixture events.
        do {
            let h = harness()
            h.permissions.statuses[.calendar] = .granted
            let now = h.clock.now
            let today = TimeHarness.utc.startOfDay(for: now)
            func at(_ hours: Double) -> Date { today.addingTimeInterval(hours * 3600) }
            let nowHours = now.timeIntervalSince(today) / 3600
            func event(_ id: String, _ title: String, _ start: Date, _ end: Date, _ calendar: String,
                       location: String? = nil, url: String? = nil, color: String) -> CalendarEvent {
                CalendarEvent(id: id, title: title, start: start, end: end, calendarName: calendar, location: location,
                              url: url.flatMap(URL.init(string:)), colorHex: color)
            }
            let gymStart: Double = min(nowHours + 5, 23)
            let gymEnd: Double = min(nowHours + 6, 23.9)
            var events: [CalendarEvent] = []
            events.append(event("standup", "Design stand-up", now.addingTimeInterval(720), now.addingTimeInterval(2520), "Work",
                                url: "https://zoom.us/j/123456789", color: "#1BADF8"))
            events.append(event("focus", "Focus block", now.addingTimeInterval(-2400), now.addingTimeInterval(300), "Work",
                                color: "#63DA38"))
            events.append(event("lunch", "Lunch with Sam", now.addingTimeInterval(7200), now.addingTimeInterval(10_800), "Home",
                                location: "Café Nord", color: "#FF9500"))
            events.append(event("gym", "Gym", at(gymStart), at(gymEnd), "Home", color: "#CC73E1"))
            events.append(event("review", "Quarterly review", at(33.5), at(34.5), "Work",
                                url: "https://meet.google.com/abc-defg-hij", color: "#1BADF8"))
            events.append(event("dentist", "Dentist", at(39), at(40), "Home", location: "12 High Street", color: "#FF9500"))
            h.calendar.events = events
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .schedule
            model.setScheduleVisible(true)
            try write(model, "schedule-granted")
            model.detach()
        }
        // Schedule, never asked.
        do {
            let h = harness()
            let model = TimePanelModel(controller: h.controller)
            model.attach()
            model.tab = .schedule
            model.setScheduleVisible(true)
            try write(model, "schedule-not-determined")
            model.detach()
        }
    }
}
