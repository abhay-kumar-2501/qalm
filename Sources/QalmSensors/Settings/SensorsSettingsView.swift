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
                EmptyView()
            } header: {
                Text("Sensors")
            } footer: {
                Text("Off: no sensor is read. Mac Stats, the Trackpad Scale and the Island have nothing to show.")
            }
            Section {
                Toggle("Extra readings (temperature, fans)", isOn: $model.undocumented)
                    .disabled(!model.sensorsEnabled)
                ForEach(model.rows) { row in rowView(row) }
            } header: {
                Text("Extra readings")
            } footer: {
                Text("These come from places macOS does not document. qalm only reads them; "
                     + "an update to macOS can break an individual reading, and qalm then hides it.")
            }
            if !model.quarantinedRows.isEmpty {
                Section {
                    ForEach(model.quarantinedRows) { row in
                        LabeledContent(row.title) {
                            Button("Try again") { model.retry(row.id) }
                        }
                    }
                } header: {
                    Text("Paused after a problem")
                } footer: {
                    Text("Each stays off until macOS is updated or you try again.")
                }
            }
            Section {
                Toggle("Show Wi-Fi network name", isOn: $model.showWiFiName)
                    .disabled(!model.sensorsEnabled)
                Text(model.showWiFiName && !model.locationGranted
                     ? "Needs Location access for qalm; until then the network name stays hidden."
                     : "macOS asks for Location access the first time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.showWiFiName && model.locationDenied {
                    HStack {
                        Text("Location access is off for qalm.")
                        Spacer()
                        Button("Open System Settings") { model.openLocationSettings() }
                    }
                }
                Toggle("List all Bluetooth devices", isOn: $model.allBluetoothDevices)
                    .disabled(!model.sensorsEnabled)
                Text("Includes devices that are paired but not connected. macOS asks for Bluetooth access the first time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Optional")
            }
        }
        .formStyle(.grouped)
    }

    private func rowView(_ row: SensorsPaneModel.Row) -> some View {
        HStack(spacing: 8) {
            Text(row.title)
            Spacer()
            stateChip(row.state)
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
