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
/// 10.11 ask for.
struct ControlSettingsView: View {
    let settings: any SettingsStoring
    let model: ControlSettingsModel
    let keepAwakeOff: @MainActor () -> Void
    let dimOff: @MainActor () -> Void

    var body: some View {
        Form {
            Section {
                SettingToggle("Lock, Sleep, Toggle Dark Mode, Empty Trash", key: .controlSystemEnabled, settings: settings)
            } header: {
                Text("System commands")
            } footer: {
                Text("Run from the command bar. Empty Trash always asks first.")
            }

            Section {
                SettingToggle("Keep awake commands", key: .controlKeepAwakeEnabled, settings: settings)
                SettingToggle("Keep the screen on too", key: .controlKeepAwakeDisplay, settings: settings)
                BatteryFloorStepper(settings: settings)
                if model.keepAwakeOn {
                    LabeledContent {
                        Button("Turn Off") { keepAwakeOff() }
                    } label: {
                        Label("Keep awake is on", systemImage: "cup.and.saucer")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            } header: {
                Text("Keep awake")
            } footer: {
                Text("Stops your Mac from going to sleep on its own. With \u{201C}Keep the screen on too\u{201D} off, the Mac stays awake but the screen can still turn off. Closing the lid still puts the Mac to sleep, unless it is plugged in with an external screen. Turns off when qalm quits. In the command bar: awake, awake 15m, awake until 17:00, awake off.")
            }

            Section {
                SettingToggle("Output, input, volume and mic mute", key: .controlAudioEnabled, settings: settings)
                if model.micMutedByQalm {
                    Label("Mic muted", systemImage: "mic.slash")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Audio")
            } footer: {
                Text("mute mic uses the input's own mute switch, like Control Center. Inputs without one have their gain set to 0 and the old gain is put back on unmute. qalm unmutes a mic it muted when this is switched off or qalm quits.")
            }

            Section {
                if DimmingFeature.isVerified {
                    SettingToggle("Dim below the lowest brightness", key: .controlDimEnabled, settings: settings)
                    if model.dimmed {
                        LabeledContent {
                            Button("Dim off") { dimOff() }
                        } label: {
                            Label("Dimmed", systemImage: "sun.min")
                                .foregroundStyle(.orange)
                        }
                    }
                } else {
                    Text("Unavailable: restoring the display after a crash could not be verified on this macOS.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Software dimming")
            } footer: {
                if DimmingFeature.isVerified {
                    Text("dim 60, dim down, dim up, dim off. Scales pixel values: it lowers contrast and saves no power. Never darker than 15% of normal; undone on dim off, on quit, and by macOS if qalm dies.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A toggle bound to a Bool setting.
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
            LabeledContent("Stop on battery at") {
                Text("\(value) %")
                    .monospacedDigit()
            }
        }
        .onChange(of: value) { _, new in settings.set(.controlKeepAwakeBatteryFloor, new) }
    }
}
