import QalmCore
import SwiftUI

/// Settings > Sensors (spec 11.1): master switch, "Undocumented sensors" with the list of what it
/// adds (each row tagged U or X, verified or not), quarantine status with "Try again", and the
/// Bluetooth and Wi-Fi name opt-ins. Every visual value comes from the HUD tokens.
struct SensorsSettingsView: View {
    @Bindable var model: SensorsPaneModel
    @Environment(\.hudRendering) private var rendering

    private var secondary: Color { HUDColor.secondaryText(rendering.accessibility) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HUDMetrics.grid * 2) {
                section("Sensors") {
                    Toggle("Read sensors", isOn: $model.sensorsEnabled)
                    caption("Off: no sensor is read and every view shows \"sensors off\".")
                }
                section("Undocumented sensors") {
                    Toggle("Use undocumented sensors", isOn: $model.undocumented)
                        .disabled(!model.sensorsEnabled)
                    caption("These read values macOS keeps in undocumented places. qalm only reads them; "
                            + "an update to macOS can break individual readings, and qalm then hides them. "
                            + "U = undocumented keys in a public framework, X = a private framework.")
                    ForEach(model.rows) { row in rowView(row) }
                }
                if !model.quarantinedRows.isEmpty {
                    section("Switched off after a crash") {
                        ForEach(model.quarantinedRows) { row in
                            HStack {
                                Text(row.title).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                                Spacer()
                                Button("Try again") { model.retry(row.id) }
                                    .buttonStyle(HUDButtonStyle(.secondary))
                            }
                        }
                        caption("Each stays off until macOS is updated or you try again.")
                    }
                }
                section("Opt-ins") {
                    Toggle("Show Wi-Fi network name", isOn: $model.showWiFiName)
                        .disabled(!model.sensorsEnabled)
                    caption(model.showWiFiName && !model.locationGranted
                            ? "Needs Location access for qalm; until then the name, BSSID and country stay hidden."
                            : "Network name, BSSID and country. macOS asks for Location access.")
                    Toggle("All Bluetooth devices", isOn: .constant(false))
                        .disabled(!model.bluetoothPathAvailable)
                    caption("Not available in this version: Bluetooth readings come from System Information "
                            + "and the audio device list, which need no permission.")
                }
            }
            .toggleStyle(HUDToggleStyle())
            .padding(HUDMetrics.cardPadding)
        }
        .background(HUDColor.panel)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            Text(HUDFormat.label(title))
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(secondary)
            content()
        }
        .padding(HUDMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(HUDFont.prose).foregroundStyle(secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func rowView(_ row: SensorsPaneModel.Row) -> some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid / 2) {
            HStack(spacing: HUDMetrics.grid) {
                HUDChip(row.sourceClass, tint: .muted)
                Text(row.title).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                Spacer()
                stateChip(row.state)
            }
            Text(row.leaves.map { $0.verified ? $0.id.rawValue : "\($0.id.rawValue) (unverified)" }
                .joined(separator: " · "))
                .font(HUDFont.micro)
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func stateChip(_ state: SensorsPaneModel.ProbeState) -> some View {
        switch state {
        case .active: HUDChip("On", state: .normal)
        case .hidden: HUDChip("Not on this Mac", tint: .primary)
        case .off: HUDChip("Off", tint: .primary)
        case .quarantined: HUDChip("Switched off", state: .warning)
        case .sensorsOff: HUDChip("Sensors off", tint: .primary)
        }
    }
}
