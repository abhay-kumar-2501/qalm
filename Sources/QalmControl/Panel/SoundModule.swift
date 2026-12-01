import QalmCore
import SwiftUI

/// Volume slider and mute, the output devices, the input picker and mic mute.
struct SoundModule: View {
    let model: ControlPanelModel

    /// `value` rounded to the nearest multiple of `step`. Pure.
    static func snap(_ value: Double, _ step: Double) -> Double { (value / step).rounded() * step }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModuleTitle("Sound")
            volumeRow
            if !model.outputs.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(model.outputs.enumerated()), id: \.element.id) { index, device in
                        outputRow(device, index: index)
                    }
                }
            }
            if !model.inputs.isEmpty { inputRow }
        }
        .nativeCard()
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2")
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            if let volume = model.volume {
                // Continuous track (no tick marks, like Control Centre), snapped to the step here.
                Slider(value: Binding(get: { volume },
                                      set: { model.setVolume(Self.snap($0, AudioProvider.volumeStep)) }),
                       in: 0...100)
                    .controlSize(.small)
                    .controlFocus(model.focus == .volume)
                    .accessibilityLabel("Volume")
                    .accessibilityValue(AudioProvider.volumeLabel(volume))
                Text(AudioProvider.volumeLabel(volume))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
                    .accessibilityHidden(true)
            } else {
                Text("This output has no volume control")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle(isOn: Binding(get: { model.outputMuted }, set: { model.setOutputMuted($0) })) {
                Image(systemName: model.outputMuted ? "speaker.slash" : "speaker.wave.2")
                    .frame(width: 18)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Mute (M)")
            .controlFocus(model.focus == .mute)
            .accessibilityLabel("Mute output")
        }
    }

    private func outputRow(_ device: AudioDevice, index: Int) -> some View {
        let isCurrent = device.id == model.currentOutput
        let symbol = DeviceSymbols.symbol(name: device.name, transport: isCurrent ? model.transport : nil)
        return Button {
            model.selectOutput(device)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .frame(width: 20)
                Text(device.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                if index < 9 {
                    Text("\(index + 1)")
                        .font(NativeType.meta)
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlFocus(model.focus == .output(device.uid))
        .accessibilityLabel(device.name)
        .accessibilityValue(isCurrent ? "Current output" : "")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            Image(systemName: model.micMuted ? "mic.slash" : "mic")
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text("Microphone")
            Picker("Microphone", selection: Binding(
                get: { model.currentInput ?? 0 },
                set: { id in if let device = model.inputs.first(where: { $0.id == id }) { model.selectInput(device) } })) {
                ForEach(model.inputs) { device in
                    Text(device.name).tag(device.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .controlFocus(model.focus == .input)
            Toggle(isOn: Binding(get: { model.micMuted }, set: { model.setMicMuted($0) })) {
                Image(systemName: model.micMuted ? "mic.slash" : "mic")
                    .frame(width: 18)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Mute microphone (⇧M)")
            .controlFocus(model.focus == .micMute)
            .accessibilityLabel("Mute microphone")
        }
    }
}
