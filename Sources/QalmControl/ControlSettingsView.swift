import QalmCore
import SwiftUI

/// Live state the Settings pane shows (what qalm currently holds).
@MainActor @Observable final class ControlSettingsModel {
    /// The keep-awake switch; its options are greyed out while it is off.
    var keepAwakeEnabled = true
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

    /// A time of day the way people write it here: "5pm" with a 12-hour clock, else "17:00".
    /// The command bar understands both.
    static func untilExample(locale: Locale = .autoupdatingCurrent) -> String {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        return format.contains("a") ? "5pm" : "17:00"
    }

    static func keepAwakeFooter(locale: Locale = .autoupdatingCurrent) -> String {
        "Stops your Mac from going to sleep on its own. With \u{201C}Keep the screen on too\u{201D} off, the Mac stays awake but the screen can still turn off. Closing the lid still puts the Mac to sleep, unless it is plugged in with an external screen. Turns off when qalm quits. In the command bar, type: awake, awake 15m, awake until \(untilExample(locale: locale)), or awake off."
    }

    static let audioFooter = "Muting the mic uses its own mute switch, like Control Center. If a mic has none, qalm turns its level down to zero and puts it back when you unmute. qalm unmutes a mic it muted when you turn this off or quit qalm."

    static let dimFooter = "In the command bar, type: dim 60, dim down, dim up, or dim off. Dimming makes the screen darker than its lowest brightness. It lowers contrast and doesn\u{2019}t save battery. It never goes below 15% of normal brightness, and it\u{2019}s undone when you turn it off, when qalm quits, or if qalm stops unexpectedly."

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
                Group {
                    SettingToggle("Keep the screen on too", key: .controlKeepAwakeDisplay, settings: settings)
                    BatteryFloorStepper(settings: settings)
                }
                .disabled(!model.keepAwakeEnabled)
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
                Text(Self.keepAwakeFooter())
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
                Text(Self.audioFooter)
            }

            Section {
                if DimmingFeature.isVerified {
                    SettingToggle("Dim below the lowest brightness", key: .controlDimEnabled, settings: settings)
                    if model.dimmed {
                        LabeledContent {
                            Button("Turn Off") { dimOff() }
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
                    Text(Self.dimFooter)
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

/// Battery floor for keep awake, 5...50%.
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
                Text("\(value)%")
                    .monospacedDigit()
            }
        }
        .onChange(of: value) { _, new in settings.set(.controlKeepAwakeBatteryFloor, new) }
    }
}
