import QalmCore
import SwiftUI

/// Live state the Settings pane shows (what qalm currently holds).
@MainActor @Observable final class ControlSettingsModel {
    var keepAwakeOn = false
    var dimmed = false
    var micMutedByQalm = false
    init() {}
}

/// Settings > Control: a switch per part, keep-awake defaults, and the notes spec 10.3 and
/// 10.11 ask for. HUD tokens only.
struct ControlSettingsView: View {
    let settings: any SettingsStoring
    let model: ControlSettingsModel
    let keepAwakeOff: @MainActor () -> Void
    let dimOff: @MainActor () -> Void
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HUDMetrics.cardPadding) {
                card("System commands") {
                    SettingToggle("Lock, Sleep, Toggle Dark Mode, Empty Trash", key: .controlSystemEnabled, settings: settings)
                    note("Run from the command bar. Empty Trash always asks first.")
                }

                card("Keep awake") {
                    SettingToggle("Keep awake commands", key: .controlKeepAwakeEnabled, settings: settings)
                    SettingToggle("Keep the display on too", key: .controlKeepAwakeDisplay, settings: settings)
                    BatteryFloorStepper(settings: settings)
                    if model.keepAwakeOn {
                        HStack {
                            HUDChip("AWAKE", tint: .accent, glyph: "cup.and.saucer")
                            Spacer()
                            Button("Stop") { keepAwakeOff() }.buttonStyle(HUDButtonStyle())
                        }
                    }
                    note("awake, awake 1h, awake until 17:00, awake display, awake off. A power assertion, not a setting: released on quit, and by macOS if qalm dies. Closing the lid still sleeps.")
                }

                card("Audio") {
                    SettingToggle("Output, input, volume and mic mute", key: .controlAudioEnabled, settings: settings)
                    if model.micMutedByQalm { HUDChip("MIC MUTED", tint: .caution, glyph: "mic.slash") }
                    note("mute mic uses the input's own mute switch, like Control Centre. Inputs without one have their gain set to 0 and the old gain is put back on unmute. qalm unmutes a mic it muted when this is switched off or qalm quits.")
                }

                card("Software dimming") {
                    if DimmingFeature.isVerified {
                        SettingToggle("Dim below the lowest brightness", key: .controlDimEnabled, settings: settings)
                        if model.dimmed {
                            HStack {
                                HUDChip("DIM", tint: .caution, glyph: "sun.min")
                                Spacer()
                                Button("Dim off") { dimOff() }.buttonStyle(HUDButtonStyle())
                            }
                        }
                        note("dim 60, dim down, dim up, dim off. Scales pixel values: it lowers contrast and saves no power. Never darker than 15% of normal; undone on dim off, on quit, and by macOS if qalm dies.")
                    } else {
                        note("Unavailable: restoring the display after a crash could not be verified on this macOS.")
                    }
                }
            }
            .padding(HUDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(HUDColor.panel)
        .foregroundStyle(HUDColor.textPrimary)
        .tint(HUDColor.accent)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let a11y = rendering.accessibility
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
        return VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            Text(HUDFormat.label(title))
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(HUDMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HUDColor.inset, in: shape)
        .overlay(shape.strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(HUDFont.micro)
            .foregroundStyle(HUDColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A HUD toggle bound to a Bool setting.
private struct SettingToggle: View {
    let title: String
    let key: SettingKey<Bool>
    let settings: any SettingsStoring
    @State private var value: Bool

    init(_ title: String, key: SettingKey<Bool>, settings: any SettingsStoring) {
        self.title = title
        self.key = key
        self.settings = settings
        _value = State(initialValue: settings.get(key))
    }

    var body: some View {
        Toggle(title, isOn: $value)
            .toggleStyle(HUDToggleStyle())
            .onChange(of: value) { _, new in settings.set(key, new) }
    }
}

/// Battery floor for keep awake, 5...50 %.
private struct BatteryFloorStepper: View {
    let settings: any SettingsStoring
    @State private var value: Int

    init(settings: any SettingsStoring) {
        self.settings = settings
        _value = State(initialValue: settings.get(.controlKeepAwakeBatteryFloor))
    }

    var body: some View {
        Stepper(value: $value, in: 5...50, step: 5) {
            HStack {
                Text("Stop on battery at")
                    .font(HUDFont.body)
                    .foregroundStyle(HUDColor.textPrimary)
                Spacer()
                Text("\(value) %")
                    .font(HUDFont.value)
                    .monospacedDigit()
                    .foregroundStyle(HUDColor.accent)
            }
        }
        .onChange(of: value) { _, new in settings.set(.controlKeepAwakeBatteryFloor, new) }
    }
}
