import Foundation
import QalmCore

/// `output [name]`, `input [name]`, `volume 40`, `volume up|down`, `mute`, `unmute`,
/// `mute mic`, `unmute mic`; plus fuzzy rows for partial words.
@MainActor final class AudioProvider: CommandProvider {
    let id = "control.audio"
    let feature = FeatureID.control
    private let controller: AudioController
    private let isEnabled: @MainActor () -> Bool
    /// Read at query time for device previews (`latest` only; never a subscription).
    private let sensors: @MainActor () -> any SensorHubProviding
    /// Shows a refused command's message in plain words (the feature's notice path).
    private let report: @MainActor (String) -> Void

    /// Volume slider of the row and the panel (spec 3.9): one keyboard notch, detents 0/50/100.
    static let volumeStep = 6.25
    static let volumeDetents: [Double] = [0, 50, 100]

    init(controller: AudioController, isEnabled: @escaping @MainActor () -> Bool = { true },
         sensors: @escaping @MainActor () -> any SensorHubProviding = { NoSensors() },
         report: @escaping @MainActor (String) -> Void = { _ in }) {
        self.report = report
        self.controller = controller
        self.isEnabled = isEnabled
        self.sensors = sensors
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

    /// A refused write is never silent: its message goes to `report`.
    static func surface(_ outcome: AudioController.Outcome, _ report: @MainActor (String) -> Void) {
        if case .failed(let message) = outcome { report(message) }
    }

    // MARK: Rows

    private func deviceRows(_ scope: AudioScope, filter: String) -> [CommandItem] {
        let controller = controller
        let report = report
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
        let hub = sensors()
        let transport = scope == .output ? hub.latest("audio.output.transport")?.value.text : nil
        return rows.map { device, score in
            let isCurrent = device.id == current
            let symbol = DeviceSymbols.symbol(name: device.name, transport: isCurrent ? transport : nil, scope: scope)
            return CommandItem(
                id: "\(id):\(label):\(device.uid)",
                title: device.name,
                subtitle: isCurrent ? "Current \(label)" : "Switch \(label) to this device",
                icon: .symbol(symbol),
                score: score,
                action: { _ in
                    Self.surface(controller.select(device, scope), report)
                    return .dismiss
                },
                accessory: isCurrent ? .checkmark : nil,
                preview: Self.devicePreview(device, scope: scope, isCurrent: isCurrent, symbol: symbol,
                                            controller: controller, hub: hub))
        }
    }

    private func volumeRow(_ argument: String, score: Double) -> CommandItem? {
        let controller = controller
        let report = report
        let level = controller.outputVolumePercent
        let now = level.map { " (now \($0)%)" } ?? ""
        switch argument {
        case "":
            return CommandItem(id: "\(id):volume", title: level.map { "Volume: \($0)%" } ?? "Volume",
                               subtitle: "Type a level: volume 40, volume up, volume down",
                               icon: .symbol("speaker.wave.2"), score: score,
                               action: { _ in .replaceQuery("volume ") },
                               accessory: level.map { .level(Double($0) / 100) },
                               control: level.map { Self.volumeControl(percent: Double($0), controller: controller, report: report) })
        case "up", "down", "+", "-":
            let up = argument == "up" || argument == "+"
            return CommandItem(id: "\(id):volume.\(up ? "up" : "down")", title: up ? "Volume up\(now)" : "Volume down\(now)",
                               icon: .symbol(up ? "speaker.plus" : "speaker.minus"), score: score,
                               action: { _ in Self.surface(controller.stepVolume(up: up), report); return .keepOpen })
        default:
            let digits = argument.hasSuffix("%") ? String(argument.dropLast()) : argument
            guard let value = Double(digits), value.isFinite else { return nil }
            let percent = AudioController.clampPercent(value)
            return CommandItem(id: "\(id):volume.set", title: "Set volume to \(Int(percent.rounded()))%",
                               subtitle: level.map { "Now \($0)%" },
                               icon: .symbol("speaker.wave.2"), score: score,
                               action: { _ in Self.surface(controller.setVolume(percent: percent), report); return .dismiss })
        }
    }

    private func outputMuteRow(mute: Bool, score: Double) -> CommandItem {
        let controller = controller
        let report = report
        // Plain `mute` toggles: when already muted it offers to unmute.
        let target = mute ? !controller.isOutputMuted : false
        return CommandItem(id: "\(id):mute", title: target ? "Mute output" : "Unmute output",
                           subtitle: controller.currentDevice(.output)?.name,
                           icon: .symbol(target ? "speaker.slash" : "speaker.wave.2"), score: score,
                           action: { _ in Self.surface(controller.setOutputMuted(target), report); return .dismiss },
                           accessory: .toggle(controller.isOutputMuted))
    }

    private func micRow(mute: Bool, score: Double) -> CommandItem {
        let controller = controller
        let report = report
        return CommandItem(id: "\(id):mic", title: mute ? "Mute microphone" : "Unmute microphone",
                           subtitle: controller.currentDevice(.input).map { "Input: \($0.name)" },
                           icon: .symbol(mute ? "mic.slash" : "mic"), score: score,
                           action: { _ in Self.surface(controller.setMicMuted(mute), report); return .dismiss },
                           accessory: .toggle(controller.isMicMuted))
    }

    private func fuzzyRows(_ text: String) -> [CommandItem] {
        var rows: [CommandItem] = []
        if let s = ControlRanking.bestScore(query: text, candidates: ["Audio Output", "output", "speakers", "headphones", "sound output"]) {
            rows.append(chooseRow(.output, score: s))
        }
        if let s = ControlRanking.bestScore(query: text, candidates: ["Audio Input", "input", "sound input"]) {
            rows.append(chooseRow(.input, score: s))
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

    /// "Choose audio output/input": the current device as accessory and preview; Tab completes to
    /// what `chooseOutput()` prefills.
    private func chooseRow(_ scope: AudioScope, score: Double) -> CommandItem {
        let controller = controller
        let output = scope == .output
        let current = controller.currentDevice(scope)
        let hub = sensors()
        let transport = output ? hub.latest("audio.output.transport")?.value.text : nil
        let completion = output ? "output " : "input "
        return CommandItem(id: "\(id):choose.\(scope.rawValue)", title: output ? "Choose audio output" : "Choose audio input",
                           subtitle: current.map { "Now: \($0.name)" },
                           icon: .symbol(output ? "hifispeaker" : "mic"), score: score,
                           action: { _ in .replaceQuery(completion) },
                           accessory: current.map { .text($0.name) },
                           preview: current.map {
                               Self.devicePreview($0, scope: scope, isCurrent: true,
                                                  symbol: DeviceSymbols.symbol(name: $0.name, transport: transport, scope: scope),
                                                  controller: controller, hub: hub)
                           },
                           completion: completion)
    }

    // MARK: Shared with the panel

    nonisolated static func volumeLabel(_ percent: Double) -> String { "\(Int(percent.rounded()))%" }

    static func volumeControl(percent: Double, controller: AudioController,
                              report: @escaping @MainActor (String) -> Void = { _ in }) -> CommandInlineControl {
        .slider(value: percent, range: 0...100, step: volumeStep, detents: volumeDetents,
                format: { volumeLabel($0) },
                set: { surface(controller.setVolume(percent: $0), report) })
    }

    /// Facts for a device: name and kind always; connection, format, volume and mute for the
    /// current device, from `SensorHub.latest` with the controller as fallback.
    static func deviceFacts(_ device: AudioDevice, scope: AudioScope, isCurrent: Bool,
                            controller: AudioController, hub: any SensorHubProviding) -> [CommandFact] {
        let kind = [device.hasOutput ? "Output" : nil, device.hasInput ? "Input" : nil].compactMap { $0 }
        var rows = [CommandFact("Name", device.name), CommandFact("Kind", kind.joined(separator: " and "))]
        guard isCurrent else {
            rows.append(CommandFact("State", "Not in use"))
            return rows
        }
        if scope == .output {
            if let transport = hub.latest("audio.output.transport")?.value.text {
                rows.append(CommandFact("Connection", transport))
            }
            if let khz = hub.latest("audio.output.sampleRate")?.value.number {
                rows.append(CommandFact("Sample rate", kilohertz(khz)))
            }
            if let channels = hub.latest("audio.output.channels")?.value.number {
                rows.append(CommandFact("Channels", "\(Int(channels))"))
            }
            let volume = hub.latest("audio.output.volume")?.value.number ?? controller.outputVolumePercent.map(Double.init)
            if let volume { rows.append(CommandFact("Volume", volumeLabel(volume))) }
            let muted = hub.latest("audio.output.muted")?.value.flag ?? controller.isOutputMuted
            rows.append(CommandFact("Muted", muted ? "Yes" : "No"))
        } else {
            if let khz = hub.latest("audio.input.sampleRate")?.value.number {
                rows.append(CommandFact("Sample rate", kilohertz(khz)))
            }
            let muted = hub.latest("audio.input.muted")?.value.flag ?? controller.isMicMuted
            rows.append(CommandFact("Muted", muted ? "Yes" : "No"))
        }
        return rows
    }

    nonisolated static func kilohertz(_ khz: Double) -> String {
        khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }

    static func devicePreview(_ device: AudioDevice, scope: AudioScope, isCurrent: Bool, symbol: String,
                              controller: AudioController, hub: any SensorHubProviding) -> CommandPreview {
        .facts(title: device.name, symbol: symbol,
               rows: deviceFacts(device, scope: scope, isCurrent: isCurrent, controller: controller, hub: hub))
    }
}
