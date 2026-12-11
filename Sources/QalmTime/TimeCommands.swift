import Foundation
import QalmCore

/// The command-bar commands of `QalmTime` (spec 10.1, 10.18): `timer <spec>`, `timers`,
/// `stopwatch`, `pomodoro`, `schedule` and `today`, plus `clock` / `plan`, which open the
/// Plan & time panel; the existing rows offer "Open in Plan & time" as a secondary action.
///
/// Scores follow the command bar's convention: a complete, valid command scores 1.0, a
/// recognised keyword with nothing to do yet 0.95, and a partial keyword a prefix-proportional
/// 0.5 to 0.85 so it interleaves sensibly with apps and system actions.
@MainActor final class TimeCommandProvider: CommandProvider {
    let id = "time.commands"
    let feature = FeatureID.time
    private let controller: TimeController
    private let openPanel: (TimePanelTab?) -> Void

    init(controller: TimeController, openPanel: @escaping (TimePanelTab?) -> Void = { _ in }) {
        self.controller = controller
        self.openPanel = openPanel
    }

    static let openInPanelTitle = "Open in Plan & time"

    /// The "Open in Plan & time" secondary action, on `tab`.
    private func openInPanel(_ tab: TimePanelTab?) -> (title: String, action: CommandAction) {
        let open = openPanel
        return (Self.openInPanelTitle, { context in
            context.host.hide()
            open(tab)
            return .dismiss
        })
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text
        return AsyncStream { continuation in
            let task = Task { @MainActor in
                let items = await self.itemsAsync(for: text)
                if !items.isEmpty, !Task.isCancelled { continuation.yield(items) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// `items(for:)`, plus the schedule words, which wait for EventKit (off the main thread).
    func itemsAsync(for text: String) async -> [CommandItem] {
        guard controller.isRunning, Self.isScheduleWord(text) else { return items(for: text) }
        let events = await withCheckedContinuation { continuation in
            controller.loadUpcomingSchedule { continuation.resume(returning: $0) }
        }
        return scheduleItems(events: events)
    }

    private static func isScheduleWord(_ text: String) -> Bool {
        ["schedule", "today"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    // MARK: Routing

    private struct Keyword {
        var word: String
        var title: String
        var subtitle: String
        var symbol: String
        /// What the hint row puts in the query bar.
        var completion: String
    }

    private static let keywords: [Keyword] = [
        Keyword(word: "timer", title: "Timer", subtitle: "Start a countdown: timer 5m tea, timer 25:00",
                symbol: "timer", completion: "timer "),
        Keyword(word: "timers", title: "Timers", subtitle: "Running timers", symbol: "timer", completion: "timers"),
        Keyword(word: "stopwatch", title: "Stopwatch", subtitle: "Start, pause or reset the stopwatch",
                symbol: "stopwatch", completion: "stopwatch"),
        Keyword(word: "pomodoro", title: "Pomodoro", subtitle: "Focus and break sessions", symbol: "brain.head.profile",
                completion: "pomodoro"),
        Keyword(word: "schedule", title: "My Schedule", subtitle: "Today and tomorrow from Calendar",
                symbol: "calendar", completion: "schedule"),
        Keyword(word: "today", title: "My Schedule", subtitle: "Today and tomorrow from Calendar",
                symbol: "calendar", completion: "today"),
        Keyword(word: "clock", title: "Plan & time", subtitle: "Timers, stopwatch, focus and your schedule",
                symbol: "clock", completion: "clock"),
        Keyword(word: "plan", title: "Plan & time", subtitle: "Timers, stopwatch, focus and your schedule",
                symbol: "clock", completion: "plan"),
    ]

    func items(for text: String) -> [CommandItem] {
        guard controller.isRunning else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let split = trimmed.firstIndex(where: \.isWhitespace)
        let word = String(trimmed[..<(split ?? trimmed.endIndex)]).lowercased()
        let rest = split.map { String(trimmed[$0...]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

        if word == "timer" { return timerItems(argument: rest) }
        guard rest.isEmpty else { return [] }
        switch word {
        case "timers": return timersList()
        case "stopwatch": return stopwatchItems()
        case "pomodoro": return pomodoroItems()
        case "schedule", "today": return []   // waits for EventKit: see `itemsAsync(for:)`
        case "clock", "plan": return panelItems()
        default: return hints(for: word)
        }
    }

    private func hints(for word: String) -> [CommandItem] {
        guard word.count >= 2 else { return [] }
        let matching = Self.keywords.filter { $0.word.hasPrefix(word) && $0.word != word }
        var seenTitles = Set<String>()
        return matching.compactMap { keyword in
            guard seenTitles.insert(keyword.title).inserted else { return nil }
            let score = 0.5 + 0.35 * Double(word.count) / Double(keyword.word.count)
            let completion = keyword.completion
            return CommandItem(id: "\(id):hint.\(keyword.word)", title: keyword.title, subtitle: keyword.subtitle,
                               icon: .symbol(keyword.symbol), score: score,
                               action: { _ in .replaceQuery(completion) })
        }
    }

    // MARK: clock / plan

    private func panelItems() -> [CommandItem] {
        let open = openPanel
        return [CommandItem(id: "\(id):panel", title: "Plan & time",
                            subtitle: "Timers, stopwatch, focus and your schedule",
                            icon: .symbol("clock"), score: 0.95,
                            action: { context in
                                context.host.hide()
                                open(nil)
                                return .dismiss
                            })]
    }

    // MARK: timer

    private func timerItems(argument: String) -> [CommandItem] {
        let controller = controller
        if argument.isEmpty {
            return [CommandItem(id: "\(id):timer", title: "Start a timer",
                                subtitle: "Type a length: 5m, 1:30 (min:sec), 1h30m, 10s or 90 (minutes), then a name",
                                icon: .symbol("timer"), score: 0.95, action: { _ in .keepOpen },
                                secondary: [openInPanel(.timers)])]
        }
        switch DurationParser.parse(argument) {
        case .failure(let error):
            return [CommandItem(id: "\(id):timer", title: error.message, subtitle: "timer 5m tea",
                                icon: .symbol("exclamationmark.triangle"), score: 0.9, action: { _ in .keepOpen })]
        case .success(let spec):
            if controller.book.isFull {
                return [CommandItem(id: "\(id):timer", title: TimeError.tooMany.message,
                                    subtitle: "Type timers to see them", icon: .symbol("exclamationmark.triangle"),
                                    score: 1.0, action: { _ in .keepOpen })]
            }
            let length = DurationFormat.clock(spec.seconds)
            let title = spec.name.map { "Start \(length) timer \u{201C}\($0)\u{201D}" } ?? "Start \(length) timer"
            let end = controller.now().addingTimeInterval(spec.seconds)
            let endText = ScheduleList.timeText(end, calendar: controller.deps.calendarSystem)
            return [CommandItem(id: "\(id):timer", title: title, subtitle: "Ends at \(endText)",
                                icon: .symbol("timer"), score: 1.0,
                                action: { _ in
                                    _ = controller.startTimer(name: spec.name, seconds: spec.seconds)
                                    return .dismiss
                                },
                                secondary: [openInPanel(.timers)])]
        }
    }

    // MARK: timers

    private func timersList() -> [CommandItem] {
        let controller = controller
        let t = controller.now()
        var rows: [CommandItem] = []
        for (index, timer) in controller.book.timers.enumerated() {
            let timerID = timer.id
            let left = DurationFormat.clock(timer.remaining(at: t))
            let subtitle = timer.isPaused
                ? "Paused"
                : "Ends at \(ScheduleList.timeText(timer.end, calendar: controller.deps.calendarSystem))"
            rows.append(CommandItem(
                id: "\(id):timer.\(timerID)", title: "\(timer.displayName)  \(left)", subtitle: subtitle,
                icon: .symbol(timer.isPaused ? "pause.circle" : "timer"), score: 0.95 - 0.005 * Double(index),
                action: { _ in .dismiss },
                secondary: [
                    (timer.isPaused ? "Resume" : "Pause", { _ in controller.togglePause(timerID); return .dismiss }),
                    ("Add 1 minute", { _ in controller.addMinute(timerID); return .dismiss }),
                    ("Cancel timer", { _ in controller.cancel(timerID); return .dismiss }),
                    openInPanel(.timers),
                ]))
        }
        if let phase = controller.book.pomodoro {
            rows.append(pomodoroRow(phase, at: t, score: 0.9))
        }
        if let stopwatch = controller.book.stopwatch {
            rows.append(stopwatchRow(stopwatch, at: t, score: 0.89))
        }
        if rows.isEmpty {
            return [CommandItem(id: "\(id):timers.none", title: "No timers running", subtitle: "Start one with timer 5m tea",
                                icon: .symbol("timer"), score: 0.95, action: { _ in .replaceQuery("timer ") })]
        }
        return rows
    }

    // MARK: stopwatch

    private func stopwatchItems() -> [CommandItem] {
        let controller = controller
        let t = controller.now()
        if let stopwatch = controller.book.stopwatch {
            return [stopwatchRow(stopwatch, at: t, score: 0.95)]
        }
        return [CommandItem(id: "\(id):stopwatch", title: "Start stopwatch", subtitle: "Counts up on the Island",
                            icon: .symbol("stopwatch"), score: 0.95,
                            action: { _ in controller.startStopwatch(); return .dismiss },
                            secondary: [openInPanel(.stopwatch)])]
    }

    private func stopwatchRow(_ stopwatch: Stopwatch, at t: Date, score: Double) -> CommandItem {
        let controller = controller
        let elapsed = DurationFormat.clock(stopwatch.elapsed(at: t))
        return CommandItem(
            id: "\(id):stopwatch", title: "Stopwatch  \(elapsed)",
            subtitle: stopwatch.isPaused ? "Paused. Return to resume" : "Running. Return to pause",
            icon: .symbol("stopwatch"), score: score,
            action: { _ in controller.toggleStopwatch(); return .dismiss },
            secondary: [("Reset stopwatch", { _ in controller.resetStopwatch(); return .dismiss }),
                        openInPanel(.stopwatch)])
    }

    // MARK: pomodoro

    private func pomodoroItems() -> [CommandItem] {
        let controller = controller
        if let phase = controller.book.pomodoro {
            return [pomodoroRow(phase, at: controller.now(), score: 0.95)]
        }
        let config = controller.pomodoroConfig
        return [CommandItem(
            id: "\(id):pomodoro", title: "Start Pomodoro",
            subtitle: "\(config.focusMinutes) min focus, \(config.shortBreakMinutes) min break, "
                + "\(config.longBreakMinutes) min break after \(config.longBreakEvery)",
            icon: .symbol("brain.head.profile"), score: 0.95,
            action: { _ in controller.startPomodoro(); return .dismiss },
            secondary: [openInPanel(.focus)])]
    }

    private func pomodoroRow(_ phase: PomodoroState, at t: Date, score: Double) -> CommandItem {
        let controller = controller
        return CommandItem(
            id: "\(id):pomodoro", title: "Stop Pomodoro",
            subtitle: "\(phase.phase.title) \(DurationFormat.clock(phase.remaining(at: t))) left, session \(phase.sessionText)",
            icon: .symbol("brain.head.profile"), score: score,
            action: { _ in controller.stopPomodoro(); return .dismiss },
            secondary: [("Skip to the next phase", { _ in controller.skipPomodoroPhase(); return .dismiss }),
                        openInPanel(.focus)])
    }

    // MARK: schedule

    private func scheduleItems(events: [CalendarEvent]) -> [CommandItem] {
        let controller = controller
        switch controller.scheduleAccess {
        case .notDetermined:
            return [CommandItem(
                id: "\(id):schedule.grant", title: "Allow calendar access to see your schedule",
                subtitle: "Read only. qalm never creates or changes events. Return asks macOS for permission",
                icon: .symbol("calendar.badge.plus"), score: 0.95,
                action: { _ in controller.requestCalendarAccess(); return .dismiss },
                secondary: [openInPanel(.schedule)])]
        case .denied:
            return [CommandItem(
                id: "\(id):schedule.denied", title: "Calendar access is off",
                subtitle: "Return opens System Settings, Privacy & Security, Calendars",
                icon: .symbol("calendar.badge.exclamationmark"), score: 0.95,
                action: { _ in controller.openCalendarPrivacySettings(); return .dismiss },
                secondary: [openInPanel(.schedule)])]
        case .granted:
            if events.isEmpty {
                return [CommandItem(id: "\(id):schedule.empty", title: "Nothing scheduled today or tomorrow",
                                    subtitle: "Return opens Calendar", icon: .symbol("calendar"), score: 0.95,
                                    action: { _ in controller.openCalendarApp(); return .dismiss },
                                    secondary: [openInPanel(.schedule)])]
            }
            let t = controller.now()
            let system = controller.deps.calendarSystem
            return events.enumerated().map { index, event in
                CommandItem(
                    id: "\(id):schedule.\(event.id)",
                    title: "\(ScheduleList.timeLabel(event, now: t, calendar: system))  \(event.title)",
                    subtitle: ScheduleList.detail(event),
                    icon: .symbol(event.meetingLink == nil ? "calendar" : "video"),
                    score: 0.95 - 0.005 * Double(index),
                    action: { _ in controller.open(event); return .dismiss },
                    secondary: [("Open Calendar", { _ in controller.openCalendarApp(); return .dismiss }),
                                openInPanel(.schedule)])
            }
        }
    }
}
