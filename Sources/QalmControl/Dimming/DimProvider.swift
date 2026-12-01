import Foundation
import QalmCore

/// `dim 60`, `dim down`, `dim up`, `dim off` (optionally followed by a display name or `main`);
/// a fuzzy "Dim screen" row for partial words. Absent while `DimmingFeature.isVerified` is false.
@MainActor final class DimProvider: CommandProvider {
    let id = "control.dim"
    let feature = FeatureID.control
    private let controller: DimmingController
    private let isEnabled: @MainActor () -> Bool

    static let keywords = ["dim screen", "dim", "darker screen", "software dimming"]

    init(controller: DimmingController, isEnabled: @escaping @MainActor () -> Bool = { true }) {
        self.controller = controller
        self.isEnabled = isEnabled
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard DimmingFeature.isVerified, isEnabled(), !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return [] }
        let (word, rest) = splitCommand(trimmed)
        // `dim <args>`; anything after `dim` that does not parse (`dim scr`) falls to the fuzzy row.
        if word == "dim", let parsed = DimmingFeature.parse(arguments: rest) {
            return row(parsed.action, displaySpec: parsed.display, score: ControlRanking.argumentScore).map { [$0] } ?? []
        }
        guard let score = ControlRanking.bestScore(query: trimmed, candidates: Self.keywords) else { return [] }
        return row(.prompt, displaySpec: nil, score: score).map { [$0] } ?? []
    }

    private func row(_ action: DimAction, displaySpec: String?, score: Double) -> CommandItem? {
        let controller = controller
        if action == .off && displaySpec == nil {
            return CommandItem(id: "\(id):off", title: "Dim off",
                               subtitle: controller.isDimmed ? "Restore every display" : "Nothing is dimmed",
                               icon: .symbol("sun.max"), score: score,
                               action: { _ in controller.off(); return .dismiss })
        }
        guard let display = controller.resolve(displaySpec) else { return nil }
        let current = controller.level(of: display.id)
        let now = current > 0 ? "now \(current)%" : "not dimmed"
        let note = "Scales pixel values: lowers contrast, saves no power"
        switch action {
        case .prompt:
            return CommandItem(id: "\(id):prompt", title: "Dim screen",
                               subtitle: "\(display.name), \(now). Type dim 60, dim down, dim up or dim off",
                               icon: .symbol("sun.min"), score: score,
                               action: { _ in .replaceQuery("dim ") })
        case .set(let percent):
            return CommandItem(id: "\(id):set", title: "Dim \(display.name) by \(percent)%",
                               subtitle: "\(now.capitalizedFirst). \(note)",
                               icon: .symbol("sun.min"), score: score,
                               action: { _ in _ = controller.set(percent, on: display); return .dismiss })
        case .darker, .brighter:
            let darker = action == .darker
            let next = DimmingFeature.stepped(current, darker: darker)
            return CommandItem(id: "\(id):\(darker ? "down" : "up")",
                               title: next == 0 ? "Undim \(display.name)" : "Dim \(display.name) by \(next)%",
                               subtitle: now.capitalizedFirst,
                               icon: .symbol(darker ? "sun.min" : "sun.max"), score: score,
                               action: { _ in _ = controller.step(darker: darker, on: display); return .keepOpen })
        case .off:
            return CommandItem(id: "\(id):off.display", title: "Undim \(display.name)", subtitle: now.capitalizedFirst,
                               icon: .symbol("sun.max"), score: score,
                               action: { _ in controller.off(display); return .dismiss })
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
