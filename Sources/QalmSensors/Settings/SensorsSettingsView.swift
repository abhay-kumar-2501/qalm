import QalmCore
import SwiftUI

/// Settings > Sensors (spec 11.1): master switch, "Undocumented sensors" with the list of what it
/// adds (each row tagged U or X, verified or not), quarantine status with "Try again", and the
/// Bluetooth and Wi-Fi name opt-ins.
struct SensorsSettingsView: View {
    @Bindable var model: SensorsPaneModel

    var body: some View {
        Form {
            Section {
                Toggle("Read sensors", isOn: $model.sensorsEnabled)
            } header: {
                Text("Sensors")
            } footer: {
                Text("Off: no sensor is read and every view shows \"sensors off\".")
            }
            Section {
                Toggle("Use undocumented sensors", isOn: $model.undocumented)
                    .disabled(!model.sensorsEnabled)
                ForEach(model.rows) { row in rowView(row) }
            } header: {
                Text("Undocumented sensors")
            } footer: {
                Text("These read values macOS keeps in undocumented places. qalm only reads them; "
                     + "an update to macOS can break individual readings, and qalm then hides them. "
                     + "U = undocumented keys in a public framework, X = a private framework.")
            }
            if !model.quarantinedRows.isEmpty {
                Section {
                    ForEach(model.quarantinedRows) { row in
                        LabeledContent(row.title) {
                            Button("Try again") { model.retry(row.id) }
                        }
                    }
                } header: {
                    Text("Switched off after a crash")
                } footer: {
                    Text("Each stays off until macOS is updated or you try again.")
                }
            }
            Section {
                Toggle("Show Wi-Fi network name", isOn: $model.showWiFiName)
                    .disabled(!model.sensorsEnabled)
                Text(model.showWiFiName && !model.locationGranted
                     ? "Needs Location access for qalm; until then the name, BSSID and country stay hidden."
                     : "Network name, BSSID and country. macOS asks for Location access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("All Bluetooth devices", isOn: .constant(false))
                    .disabled(!model.bluetoothPathAvailable)
            } header: {
                Text("Opt-ins")
            } footer: {
                Text("Bluetooth is not available in this version: readings come from System Information "
                     + "and the audio device list, which need no permission.")
            }
        }
        .formStyle(.grouped)
    }

    private func rowView(_ row: SensorsPaneModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TagLabel(row.sourceClass, tint: .muted)
                Text(row.title)
                Spacer()
                stateChip(row.state)
            }
            Text(row.leaves.map { $0.verified ? $0.id.rawValue : "\($0.id.rawValue) (unverified)" }
                .joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func stateChip(_ state: SensorsPaneModel.ProbeState) -> some View {
        switch state {
        case .active: StatusBadge("On", state: .normal)
        case .hidden: TagLabel("Not on this Mac")
        case .off: TagLabel("Off")
        case .quarantined: StatusBadge("Switched off", state: .warning)
        case .sensorsOff: TagLabel("Sensors off")
        }
    }
}
