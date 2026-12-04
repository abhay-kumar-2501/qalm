import AppKit
import QalmCore

/// `dim 60`, `dim down`, `dim up`, `dim off` (optionally followed by a display name or `main`);
/// a fuzzy "Dim screen" row for partial words. Absent while `DimmingFeature.isVerified` is false.
@MainActor final class DimProvider: CommandProvider {
    let id = "control.dim"
    let feature = FeatureID.control
    private let controller: DimmingController
    private let isEnabled: @MainActor () -> Bool
    private let aspect: @MainActor (UInt32) -> CGFloat
    /// Shows a refused command's message in plain words (the feature's notice path).
    private let report: @MainActor (String) -> Void

    static let keywords = ["dim screen", "dim", "darker screen", "software dimming"]
    /// Slider detents of the row (spec 3.9): off and the 0.15 gamma floor.
    static let detents: [Double] = [0, 100]
    static let caption = "Lowers contrast; saves no power."

    init(controller: DimmingController, isEnabled: @escaping @MainActor () -> Bool = { true },
         aspect: @escaping @MainActor (UInt32) -> CGFloat = DimProvider.screenAspect,
         report: @escaping @MainActor (String) -> Void = { _ in }) {
        self.report = report
        self.controller = controller
        self.isEnabled = isEnabled
        self.aspect = aspect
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
        let report = report
        if action == .off && displaySpec == nil {
            return CommandItem(id: "\(id):off", title: "Dim off",
                               subtitle: controller.isDimmed ? "Restore every display" : "Nothing is dimmed",
                               icon: .symbol("sun.max"), score: score,
                               action: { _ in Self.surface(controller.off(), report); return .dismiss })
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
                               action: { _ in .replaceQuery("dim ") },
                               accessory: .level(Double(current) / 100),
                               preview: screensPreview(),
                               control: Self.slider(level: current, display: display, controller: controller, report: report))
        case .set(let percent):
            return CommandItem(id: "\(id):set", title: "Dim \(display.name) by \(percent)%",
                               subtitle: "\(now.capitalizedFirst). \(note)",
                               icon: .symbol("sun.min"), score: score,
                               action: { _ in Self.surface(controller.set(percent, on: display), report); return .dismiss })
        case .darker, .brighter:
            let darker = action == .darker
            let next = DimmingFeature.stepped(current, darker: darker)
            return CommandItem(id: "\(id):\(darker ? "down" : "up")",
                               title: next == 0 ? "Undim \(display.name)" : "Dim \(display.name) by \(next)%",
                               subtitle: now.capitalizedFirst,
                               icon: .symbol(darker ? "sun.min" : "sun.max"), score: score,
                               action: { _ in Self.surface(controller.step(darker: darker, on: display), report); return .keepOpen })
        case .off:
            return CommandItem(id: "\(id):off.display", title: "Undim \(display.name)", subtitle: now.capitalizedFirst,
                               icon: .symbol("sun.max"), score: score,
                               action: { _ in Self.surface(controller.off(display), report); return .dismiss })
        }
    }

    /// One miniature per display, darkened by its level, with a caption line each.
    private func screensPreview() -> CommandPreview {
        let displays = controller.displays()
        let specs = displays.map { Self.miniScreen($0, level: controller.level(of: $0.id), aspect: aspect($0.id)) }
        let lines = displays.map { "\($0.name): \(Self.levelLabel(Double(controller.level(of: $0.id))))" }
        return .screens(specs, caption: lines + [Self.caption])
    }

    /// A refused write is never silent: its message goes to `report`.
    static func surface(_ outcome: DimmingController.Outcome, _ report: @MainActor (String) -> Void) {
        if case .failed(let message) = outcome { report(message) }
    }

    // MARK: Shared with the panel

    /// "Off" at 0, else "40%".
    nonisolated static func levelLabel(_ percent: Double) -> String {
        let p = Int(percent.rounded())
        return p == 0 ? "Off" : "\(p)%"
    }

    static func slider(level: Int, display: DimDisplay, controller: DimmingController,
                       report: @escaping @MainActor (String) -> Void = { _ in }) -> CommandInlineControl {
        .slider(value: Double(level), range: 0...100, step: Double(DimmingFeature.step), detents: detents,
                format: { levelLabel($0) },
                set: { surface(controller.set(Int($0.rounded()), on: display), report) })
    }

    static func miniScreen(_ display: DimDisplay, level: Int, aspect: CGFloat) -> MiniScreenSpec {
        MiniScreenSpec(aspect: aspect, visible: CGRect(x: 0, y: 0.03, width: 1, height: 0.97),
                       dim: MiniScreenSpec.dimOpacity(percent: Double(level)), name: display.name)
    }

    /// Width / height of the screen with this display ID; 16:10 when unknown.
    static func screenAspect(_ id: UInt32) -> CGFloat {
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  number.uint32Value == id, screen.frame.height > 0 else { continue }
            return screen.frame.width / screen.frame.height
        }
        return 1.6
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
