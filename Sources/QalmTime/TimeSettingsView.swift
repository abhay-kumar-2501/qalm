import QalmCore
import SwiftUI

/// What the calendar section says for each permission state.
enum CalendarSettingsCopy {
    static func explanation(status: PermissionStatus, enabled: Bool) -> String {
        switch status {
        case .granted:
            return enabled
                ? "Calendar access is on. qalm shows the next event from 10 minutes before it starts. It only reads events."
                : "Calendar access is on. Switch the activity on to see the next event on the Island."
        case .notDetermined:
            return "qalm asks for Calendar access when you switch this on. Until then it never reads your calendar."
        case .denied:
            return "Calendar access is off, so qalm cannot read events. Allow it in System Settings, Privacy & Security, Calendars."
        }
    }

    /// The denied state is the only one that needs the System Settings button.
    static func showsSettingsButton(status: PermissionStatus) -> Bool { status == .denied }
}

/// Settings pane for the Time feature: timer sound, Pomodoro lengths, calendar activity.
struct TimeSettingsView: View {
    let settings: any SettingsStoring
    let permissions: any PermissionChecking
    let sound: any SoundPlaying

    @State private var soundName: String
    @State private var focus: Int
    @State private var shortBreak: Int
    @State private var longBreak: Int
    @State private var longBreakEvery: Int
    @State private var calendarOn: Bool
    @State private var status: PermissionStatus
    @State private var statusToken: ObservationToken?

    init(settings: any SettingsStoring, permissions: any PermissionChecking, sound: any SoundPlaying) {
        self.settings = settings
        self.permissions = permissions
        self.sound = sound
        _soundName = State(initialValue: settings.get(.timeSound))
        _focus = State(initialValue: settings.get(.pomodoroFocusMinutes))
        _shortBreak = State(initialValue: settings.get(.pomodoroShortBreakMinutes))
        _longBreak = State(initialValue: settings.get(.pomodoroLongBreakMinutes))
        _longBreakEvery = State(initialValue: settings.get(.pomodoroLongBreakEvery))
        _calendarOn = State(initialValue: settings.get(.timeCalendarActivity))
        _status = State(initialValue: permissions.status(.calendar))
    }

    var body: some View {
        Form {
            Section {
                soundRow
            } header: {
                Text("Timer sound")
            } footer: {
                Text("When the Island is off, a finished timer sends a macOS notification. If notifications are turned off for qalm, it shows a notice in qalm and plays a sound instead.")
            }
            Section {
                stepperRow("Focus", value: $focus, range: 1...240, unit: "min") { settings.set(.pomodoroFocusMinutes, $0) }
                stepperRow("Short break", value: $shortBreak, range: 1...120, unit: "min") { settings.set(.pomodoroShortBreakMinutes, $0) }
                stepperRow("Long break", value: $longBreak, range: 1...240, unit: "min") { settings.set(.pomodoroLongBreakMinutes, $0) }
                stepperRow("Long break after", value: $longBreakEvery, range: 2...12, unit: "sessions") { settings.set(.pomodoroLongBreakEvery, $0) }
            } header: {
                Text("Pomodoro")
            } footer: {
                Text("Type pomodoro in the command bar to start. The Island shows focus or break with a countdown.")
            }
            Section {
                Toggle("Show the next meeting on the Island", isOn: $calendarOn)
                    .onChange(of: calendarOn) { _, new in
                        settings.set(.timeCalendarActivity, new)
                        status = permissions.status(.calendar)
                    }
                if CalendarSettingsCopy.showsSettingsButton(status: status) {
                    Button("Open System Settings") { permissions.openSystemSettings(for: .calendar) }
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text(CalendarSettingsCopy.explanation(status: status, enabled: calendarOn))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            status = permissions.status(.calendar)
            // Watch the permission only while this pane is on screen.
            statusToken = permissions.observe { permission, new in
                if permission == .calendar { status = new }
            }
        }
        .onDisappear {
            statusToken?.cancel()
            statusToken = nil
        }
    }

    private var soundRow: some View {
        HStack(spacing: 8) {
            Picker("Sound", selection: $soundName) {
                Text("None").tag("")
                ForEach(TimeSounds.names, id: \.self) { Text($0).tag($0) }
            }
            .onChange(of: soundName) { _, new in
                settings.set(.timeSound, new)
                sound.play(named: new)
            }
            Button("Play") { sound.play(named: soundName) }
                .disabled(soundName.isEmpty)
        }
    }

    private func stepperRow(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String,
                            write: @escaping (Int) -> Void) -> some View {
        Stepper(value: value, in: range) {
            LabeledContent(label) {
                Text("\(value.wrappedValue) \(unit)")
                    .monospacedDigit()
            }
        }
        .onChange(of: value.wrappedValue) { _, new in write(new) }
    }
}
