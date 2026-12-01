import Foundation
import QalmCore

/// `output [name]`, `input [name]`, `volume 40`, `volume up|down`, `mute`, `unmute`,
/// `mute mic`, `unmute mic`; plus fuzzy rows for partial words.
@MainActor final class AudioProvider: CommandProvider {
    let id = "control.audio"
    let feature = FeatureID.control
    private let controller: AudioController
    private let isEnabled: @MainActor () -> Bool

    init(controller: AudioController, isEnabled: @escaping @MainActor () -> Bool = { true }) {
        self.controller = controller
        self.isEnabled = isEnabled
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard isEnabled(), !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return [] }
        let (word, rest) = splitCommand(trimmed)
        let score = ControlRanking.argumentScore
        switch word {
        case "output", "input":
            return deviceRows(word == "output" ? .output : .input, filter: rest)
        case "volume", "vol":
            if let row = volumeRow(rest, score: score) { return [row] }
            return []
        case "mute", "unmute":
            let mute = word == "mute"
            if ["mic", "microphone", "input"].contains(rest) { return [micRow(mute: mute, score: score)] }
            if rest.isEmpty || rest == "output" || rest == "sound" { return [outputMuteRow(mute: mute, score: score)] }
            return []
        case "mic", "microphone":
            if rest.isEmpty { return [micRow(mute: !controller.isMicMuted, score: score)] }
            if rest == "mute" || rest == "off" { return [micRow(mute: true, score: score)] }
            if rest == "unmute" || rest == "on" { return [micRow(mute: false, score: score)] }
            return []
        default:
            return fuzzyRows(trimmed)
        }
    }

    // MARK: Rows

    private func deviceRows(_ scope: AudioScope, filter: String) -> [CommandItem] {
        let controller = controller
        let current = controller.currentDevice(scope)?.id
        var rows: [(AudioDevice, Double)] = []
        for device in controller.devices(scope) {
            if filter.isEmpty {
                rows.append((device, ControlRanking.argumentScore))
            } else if let match = FuzzyMatcher.score(query: filter, candidate: device.name) {
                rows.append((device, 0.5 + 0.4 * match.score))
            }
        }
        if !filter.isEmpty { rows.sort { $0.1 > $1.1 } }
        let label = scope == .output ? "output" : "input"
        return rows.map { device, score in
            let isCurrent = device.id == current
            return CommandItem(
                id: "\(id):\(label):\(device.uid)",
                title: device.name,
                subtitle: isCurrent ? "Current \(label)" : "Switch \(label) to this device",
                icon: .symbol(isCurrent ? "checkmark.circle" : (scope == .output ? "hifispeaker" : "mic")),
                score: score,
                action: { _ in
                    _ = controller.select(device, scope)
                    return .dismiss
                })
        }
    }

    private func volumeRow(_ argument: String, score: Double) -> CommandItem? {
        let controller = controller
        let level = controller.outputVolumePercent
        let now = level.map { " (now \($0)%)" } ?? ""
        switch argument {
        case "":
            return CommandItem(id: "\(id):volume", title: level.map { "Volume: \($0)%" } ?? "Volume",
                               subtitle: "Type a level: volume 40, volume up, volume down",
                               icon: .symbol("speaker.wave.2"), score: score,
                               action: { _ in .replaceQuery("volume ") })
        case "up", "down", "+", "-":
            let up = argument == "up" || argument == "+"
            return CommandItem(id: "\(id):volume.\(up ? "up" : "down")", title: up ? "Volume up\(now)" : "Volume down\(now)",
                               icon: .symbol(up ? "speaker.plus" : "speaker.minus"), score: score,
                               action: { _ in _ = controller.stepVolume(up: up); return .keepOpen })
        default:
            let digits = argument.hasSuffix("%") ? String(argument.dropLast()) : argument
            guard let value = Double(digits) else { return nil }
            let percent = AudioController.clampPercent(value)
            return CommandItem(id: "\(id):volume.set", title: "Set volume to \(Int(percent.rounded()))%",
                               subtitle: level.map { "Now \($0)%" },
                               icon: .symbol("speaker.wave.2"), score: score,
                               action: { _ in _ = controller.setVolume(percent: percent); return .dismiss })
        }
    }

    private func outputMuteRow(mute: Bool, score: Double) -> CommandItem {
        let controller = controller
        // Plain `mute` toggles: when already muted it offers to unmute.
        let target = mute ? !controller.isOutputMuted : false
        return CommandItem(id: "\(id):mute", title: target ? "Mute output" : "Unmute output",
                           subtitle: controller.currentDevice(.output)?.name,
                           icon: .symbol(target ? "speaker.slash" : "speaker.wave.2"), score: score,
                           action: { _ in _ = controller.setOutputMuted(target); return .dismiss })
    }

    private func micRow(mute: Bool, score: Double) -> CommandItem {
        let controller = controller
        return CommandItem(id: "\(id):mic", title: mute ? "Mute microphone" : "Unmute microphone",
                           subtitle: controller.currentDevice(.input).map { "Input: \($0.name)" },
                           icon: .symbol(mute ? "mic.slash" : "mic"), score: score,
                           action: { _ in _ = controller.setMicMuted(mute); return .dismiss })
    }

    private func fuzzyRows(_ text: String) -> [CommandItem] {
        var rows: [CommandItem] = []
        if let s = ControlRanking.bestScore(query: text, candidates: ["Audio Output", "output", "speakers", "headphones", "sound output"]) {
            rows.append(CommandItem(id: "\(id):choose.output", title: "Choose audio output",
                                    subtitle: controller.currentDevice(.output).map { "Now: \($0.name)" },
                                    icon: .symbol("hifispeaker"), score: s,
                                    action: { _ in .replaceQuery("output ") }))
        }
        if let s = ControlRanking.bestScore(query: text, candidates: ["Audio Input", "input", "sound input"]) {
            rows.append(CommandItem(id: "\(id):choose.input", title: "Choose audio input",
                                    subtitle: controller.currentDevice(.input).map { "Now: \($0.name)" },
                                    icon: .symbol("mic"), score: s,
                                    action: { _ in .replaceQuery("input ") }))
        }
        let micMuted = controller.isMicMuted
        if let s = ControlRanking.bestScore(query: text, candidates: ["mute mic", "unmute mic", "microphone", "mic mute"]) {
            rows.append(micRow(mute: !micMuted, score: s))
        }
        if let s = ControlRanking.bestScore(query: text, candidates: ["volume", "sound volume"]),
           let row = volumeRow("", score: s) {
            rows.append(row)
        }
        return rows.sorted { $0.score > $1.score }
    }
}
