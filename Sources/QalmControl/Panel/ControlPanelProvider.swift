import Foundation
import QalmCore

/// "Controls", "Sound" and "Display": each opens the control panel, centred (spec 5.1).
@MainActor final class ControlPanelProvider: CommandProvider {
    let id = "control.panel"
    let feature = FeatureID.control
    private let isEnabled: @MainActor (ControlPart) -> Bool
    private let open: @MainActor (ControlPart?) -> Void

    struct Entry {
        let key: String
        let title: String
        let subtitle: String
        let symbol: String
        let keywords: [String]
        let parts: [ControlPart]
        let focus: ControlPart?
    }

    static let entries = [
        Entry(key: "controls", title: "Controls", subtitle: "Sound, keep awake, dimming and system in one panel",
              symbol: "switch.2", keywords: ["control centre", "control center", "quick settings", "control panel"],
              parts: ControlPart.panelOrder, focus: nil),
        Entry(key: "sound", title: "Sound", subtitle: "Volume, output and microphone",
              symbol: "speaker.wave.2", keywords: ["sound settings", "audio"], parts: [.audio], focus: .audio),
        Entry(key: "display", title: "Display", subtitle: "Dimming and dark mode",
              symbol: "display", keywords: ["screen", "dark mode panel"], parts: [.dim, .system], focus: .dim),
    ]

    init(isEnabled: @escaping @MainActor (ControlPart) -> Bool,
         open: @escaping @MainActor (ControlPart?) -> Void) {
        self.isEnabled = isEnabled
        self.open = open
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return [] }
        let open = open
        return Self.entries.compactMap { entry in
            guard entry.parts.contains(where: isEnabled),
                  let score = ControlRanking.bestScore(query: trimmed, candidates: [entry.title] + entry.keywords) else { return nil }
            let focus = entry.focus == .dim && !isEnabled(.dim) ? .system : entry.focus
            return CommandItem(id: "\(id):\(entry.key)", title: entry.title, subtitle: entry.subtitle,
                               icon: .symbol(entry.symbol), score: score,
                               action: { context in
                                   context.host.hide()
                                   open(focus)
                                   return .dismiss
                               })
        }
        .sorted { $0.score > $1.score }
    }
}
