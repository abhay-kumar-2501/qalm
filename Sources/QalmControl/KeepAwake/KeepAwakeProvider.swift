import Foundation
import QalmCore

/// The keep-awake durations offered by the row's choices and the panel's segmented picker
/// (spec 3.9, 5.1). The panel adds one more segment, "Until…", for a time of day. Pure.
enum KeepAwakeDurations {
    static let options = ["15 min", "1 h", "Until off"]
    /// Seconds per option; nil holds until switched off.
    static let seconds: [TimeInterval?] = [900, 3600, nil]
    /// The index of "Until off".
    static let untilOffIndex = 2

    /// End date of option `index` from `now` (nil: until switched off, or an index out of range).
    static func until(_ index: Int, from now: Date) -> Date? {
        guard seconds.indices.contains(index), let s = seconds[index] else { return nil }
        return now.addingTimeInterval(s)
    }

    /// The option matching the state: "Until off" for an open-ended hold, nil otherwise.
    static func selected(for state: KeepAwakeController.State) -> Int? {
        if case .on(_, nil) = state { return untilOffIndex }
        return nil
    }

    /// `1 h 5 min left`, `12 min left`, `under a minute left`.
    static func remainingText(until: Date, now: Date) -> String {
        let left = until.timeIntervalSince(now)
        guard left.isFinite else { return "ending now" }
        // Clamped so a far-future end can't overflow the Int.
        let minutes = Int((min(left, DurationParser.maxSeconds * 60) / 60).rounded(.up))
        if minutes <= 1 { return until > now ? "under a minute left" : "ending now" }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min left" }
        return m == 0 ? "\(h) h left" : "\(h) h \(m) min left"
    }

    /// Facts for the preview: state, end, time left, screen, battery floor.
    static func facts(state: KeepAwakeController.State, displayByDefault: Bool, batteryFloor: Int,
                      now: Date = Date()) -> [CommandFact] {
        var rows: [CommandFact] = []
        switch state {
        case .off:
            rows.append(CommandFact("Keep awake", "Off"))
            rows.append(CommandFact("Screen", displayByDefault ? "Stays on" : "Can turn off"))
        case .on(let display, let until):
            rows.append(CommandFact("Keep awake", "On"))
            if let until {
                rows.append(CommandFact("Until", until.formatted(date: .omitted, time: .shortened)))
                rows.append(CommandFact("Time left", remainingText(until: until, now: now)))
            } else {
                rows.append(CommandFact("Until", "You turn it off"))
            }
            rows.append(CommandFact("Screen", display ? "Stays on" : "Can turn off"))
        }
        rows.append(CommandFact("Stops on battery at", "\(batteryFloor)%"))
        return rows
    }
}

/// `awake`, `awake 1h`, `awake until 17:00`, `awake display …`, `awake off`; plus a fuzzy
/// "Keep Awake" row for partial words (`awa`, `caffeinate`).
@MainActor final class KeepAwakeProvider: CommandProvider {
    let id = "control.awake"
    let feature = FeatureID.control
    private let controller: KeepAwakeController
    private let displayByDefault: @MainActor () -> Bool
    private let isEnabled: @MainActor () -> Bool
    private let now: @MainActor () -> Date
    private let report: @MainActor (KeepAwakeController.StartResult) -> Void
    private let batteryFloor: @MainActor () -> Int

    static let keywords = ["keep awake", "awake", "caffeinate", "prevent sleep", "no sleep", "amphetamine"]

    init(controller: KeepAwakeController,
         displayByDefault: @escaping @MainActor () -> Bool = { true },
         isEnabled: @escaping @MainActor () -> Bool = { true },
         now: @escaping @MainActor () -> Date = { Date() },
         report: @escaping @MainActor (KeepAwakeController.StartResult) -> Void = { _ in },
         batteryFloor: @escaping @MainActor () -> Int = { 15 }) {
        self.controller = controller
        self.displayByDefault = displayByDefault
        self.isEnabled = isEnabled
        self.now = now
        self.report = report
        self.batteryFloor = batteryFloor
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard isEnabled(), !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return [] }
        let (word, rest) = splitCommand(trimmed)
        if word == "awake" {
            guard let command = AwakeCommand.parse(arguments: rest) else {
                return AwakeCommand.isTooLong(arguments: rest) ? [tooLongHint()] : []
            }
            return [item(for: command, explicit: !rest.isEmpty, score: ControlRanking.argumentScore)]
        }
        guard let score = ControlRanking.bestScore(query: trimmed, candidates: Self.keywords) else { return [] }
        return [item(for: .hold(.indefinite, display: displayByDefault()), explicit: false, score: score)]
    }

    private func tooLongHint() -> CommandItem {
        CommandItem(id: "\(id):tooLong", title: "Keep awake goes up to 7 days",
                    subtitle: "Try a shorter time, like awake 8h", icon: .symbol("moon.zzz"),
                    score: ControlRanking.argumentScore, action: { _ in .keepOpen })
    }

    private func item(for command: AwakeCommand, explicit: Bool, score: Double) -> CommandItem {
        let controller = controller
        let report = report
        let now = now
        switch command {
        case .off:
            return CommandItem(id: "\(id):off", title: "Turn off keep awake",
                               subtitle: controller.isOn ? Self.onText(controller.state, now: now()) : "Keep awake is already off",
                               icon: .symbol("moon.zzz"), score: score,
                               action: { _ in controller.release(.user); return .dismiss })
        case .hold(.indefinite, _) where controller.isOn && !explicit:
            // Plain `awake` while held is the toggle.
            return decorated(CommandItem(id: "\(id):toggle", title: "Turn off keep awake",
                                         subtitle: Self.onText(controller.state, now: now()),
                                         icon: .symbol("moon.zzz"), score: score,
                                         action: { _ in controller.release(.user); return .dismiss }))
        case .hold(let span, let explicitDisplay):
            let display = explicitDisplay || displayByDefault()
            var subtitle = display ? "Your Mac and its screen stay on" : "Your Mac stays awake; the screen can turn off"
            if case .until(let h, let m) = span, let end = span.endDate(from: now()),
               !Calendar.current.isDate(end, inSameDayAs: now()) {
                subtitle += " · \(DurationParser.clockText(hour: h, minute: m)) tomorrow"
            }
            let row = CommandItem(id: "\(id):hold", title: span.title(display: display), subtitle: subtitle,
                                  icon: .symbol(display ? "sun.max" : "cup.and.saucer"), score: score,
                                  action: { _ in
                                      let result = controller.start(display: display, until: span.endDate(from: now()))
                                      report(result)
                                      return .dismiss
                                  })
            // Only the plain toggle row gets the state and the duration choices (spec 5.2).
            return explicit ? row : decorated(row)
        }
    }

    /// Adds the state accessory, the duration choices and the facts preview to the toggle row.
    private func decorated(_ row: CommandItem) -> CommandItem {
        let controller = controller
        let report = report
        let now = now
        let displayByDefault = displayByDefault
        var row = row
        switch controller.state {
        case .on(_, let until?): row.accessory = .countdown(until)
        case .on: row.accessory = .toggle(true)
        case .off: row.accessory = .toggle(false)
        }
        row.control = .choices(options: KeepAwakeDurations.options,
                               selected: KeepAwakeDurations.selected(for: controller.state),
                               pick: { index in
                                   let display: Bool
                                   if case .on(let d, _) = controller.state { display = d } else { display = displayByDefault() }
                                   report(controller.start(display: display, until: KeepAwakeDurations.until(index, from: now())))
                               })
        row.preview = .facts(title: "Keep awake", symbol: controller.isOn ? "cup.and.saucer.fill" : "cup.and.saucer",
                             rows: KeepAwakeDurations.facts(state: controller.state, displayByDefault: displayByDefault(),
                                                            batteryFloor: batteryFloor(), now: now()))
        return row
    }

    /// "On until 17:00 · 42 min left", "On until you turn it off".
    static func onText(_ state: KeepAwakeController.State, now: Date) -> String {
        guard case .on(_, let until) = state else { return "Keep awake is off" }
        guard let until else { return "On until you turn it off" }
        return "On until \(until.formatted(date: .omitted, time: .shortened)) · \(KeepAwakeDurations.remainingText(until: until, now: now))"
    }
}
