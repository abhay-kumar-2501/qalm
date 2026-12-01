import Foundation
import QalmCore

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

    static let keywords = ["keep awake", "awake", "caffeinate", "prevent sleep", "no sleep", "amphetamine"]

    init(controller: KeepAwakeController,
         displayByDefault: @escaping @MainActor () -> Bool = { false },
         isEnabled: @escaping @MainActor () -> Bool = { true },
         now: @escaping @MainActor () -> Date = { Date() },
         report: @escaping @MainActor (KeepAwakeController.StartResult) -> Void = { _ in }) {
        self.controller = controller
        self.displayByDefault = displayByDefault
        self.isEnabled = isEnabled
        self.now = now
        self.report = report
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard isEnabled(), !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return [] }
        let (word, rest) = splitCommand(trimmed)
        if word == "awake" {
            guard let command = AwakeCommand.parse(arguments: rest) else { return [] }
            return [item(for: command, explicit: !rest.isEmpty, score: ControlRanking.argumentScore)]
        }
        guard let score = ControlRanking.bestScore(query: trimmed, candidates: Self.keywords) else { return [] }
        return [item(for: .hold(.indefinite, display: displayByDefault()), explicit: false, score: score)]
    }

    private func item(for command: AwakeCommand, explicit: Bool, score: Double) -> CommandItem {
        let controller = controller
        let report = report
        let now = now
        switch command {
        case .off:
            return CommandItem(id: "\(id):off", title: "Stop keeping awake",
                               subtitle: controller.isOn ? "Release the power assertion" : "Keep awake is off",
                               icon: .symbol("moon.zzz"), score: score,
                               action: { _ in controller.release(.user); return .dismiss })
        case .hold(.indefinite, _) where controller.isOn && !explicit:
            // Plain `awake` while held is the toggle.
            return CommandItem(id: "\(id):toggle", title: "Stop keeping awake",
                               subtitle: "Keep awake is on", icon: .symbol("moon.zzz"), score: score,
                               action: { _ in controller.release(.user); return .dismiss })
        case .hold(let span, let explicitDisplay):
            let display = explicitDisplay || displayByDefault()
            var subtitle = display ? "Prevents system and display sleep" : "Prevents idle system sleep; the display may sleep"
            if case .until(let h, let m) = span, let end = span.endDate(from: now()),
               !Calendar.current.isDate(end, inSameDayAs: now()) {
                subtitle += " · \(DurationParser.clockText(hour: h, minute: m)) tomorrow"
            }
            return CommandItem(id: "\(id):hold", title: span.title(display: display), subtitle: subtitle,
                               icon: .symbol(display ? "sun.max" : "cup.and.saucer"), score: score,
                               action: { _ in
                                   let result = controller.start(display: display, until: span.endDate(from: now()))
                                   report(result)
                                   return .dismiss
                               })
        }
    }
}
