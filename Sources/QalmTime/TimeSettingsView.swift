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
/// HUD tokens only; under `appearance.style == system` it falls back to the system look.
struct TimeSettingsView: View {
    let settings: any SettingsStoring
    let permissions: any PermissionChecking
    let sound: any SoundPlaying

    @Environment(\.hudRendering) private var rendering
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

    private var isHUD: Bool { rendering.style == .hud }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HUDMetrics.grid * 3) {
                section("Timer sound") { soundRow }
                section("Pomodoro") { pomodoroRows }
                section("Calendar") { calendarRows }
            }
            .padding(HUDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(isHUD ? HUDColor.panel : Color.clear)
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

    // MARK: Sections

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid * 1.5) {
            Text(isHUD ? title.uppercased() : title)
                .font(isHUD ? HUDFont.label : .headline)
                .tracking(isHUD ? HUDFont.labelTracking : 0)
                .foregroundStyle(isHUD ? HUDColor.secondaryText(rendering.accessibility) : Color.secondary)
            content()
            Divider().overlay(isHUD ? HUDColor.divider(rendering.accessibility) : Color.clear)
        }
    }

    private var soundRow: some View {
        HStack(spacing: HUDMetrics.grid) {
            Picker("Sound", selection: $soundName) {
                Text("None").tag("")
                ForEach(TimeSounds.names, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 180)
            .onChange(of: soundName) { _, new in
                settings.set(.timeSound, new)
                sound.play(named: new)
            }
            Button("Play") { sound.play(named: soundName) }
                .buttonStyle(.hudSecondary)
                .disabled(soundName.isEmpty)
        }
        .font(body(.body))
    }

    private var pomodoroRows: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            stepperRow("Focus", value: $focus, range: 1...240, unit: "min") { settings.set(.pomodoroFocusMinutes, $0) }
            stepperRow("Short break", value: $shortBreak, range: 1...120, unit: "min") { settings.set(.pomodoroShortBreakMinutes, $0) }
            stepperRow("Long break", value: $longBreak, range: 1...240, unit: "min") { settings.set(.pomodoroLongBreakMinutes, $0) }
            stepperRow("Long break after", value: $longBreakEvery, range: 2...12, unit: "sessions") { settings.set(.pomodoroLongBreakEvery, $0) }
            Text("Type pomodoro in the command bar to start. The Island shows FOCUS or BREAK with a countdown.")
                .font(body(.micro))
                .foregroundStyle(isHUD ? HUDColor.textTertiary : Color.secondary)
        }
    }

    private func stepperRow(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String,
                            write: @escaping (Int) -> Void) -> some View {
        Stepper(value: value, in: range) {
            HStack {
                Text(label)
                    .foregroundStyle(isHUD ? HUDColor.textPrimary : Color.primary)
                Spacer()
                Text("\(value.wrappedValue) \(unit)")
                    .monospacedDigit()
                    .foregroundStyle(isHUD ? HUDColor.secondaryText(rendering.accessibility) : Color.secondary)
            }
        }
        .font(body(.body))
        .frame(maxWidth: 320)
        .onChange(of: value.wrappedValue) { _, new in write(new) }
    }

    private var calendarRows: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            calendarToggle
                .font(body(.body))
                .onChange(of: calendarOn) { _, new in
                    settings.set(.timeCalendarActivity, new)
                    status = permissions.status(.calendar)
                }
            Text(CalendarSettingsCopy.explanation(status: status, enabled: calendarOn))
                .font(body(.micro))
                .foregroundStyle(isHUD ? HUDColor.secondaryText(rendering.accessibility) : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if CalendarSettingsCopy.showsSettingsButton(status: status) {
                Button("Open System Settings") { permissions.openSystemSettings(for: .calendar) }
                    .buttonStyle(.hudSecondary)
            }
        }
    }

    @ViewBuilder private var calendarToggle: some View {
        let toggle = Toggle(isOn: $calendarOn) {
            Text("Show the next meeting on the Island")
                .foregroundStyle(isHUD ? HUDColor.textPrimary : Color.primary)
        }
        if isHUD { toggle.toggleStyle(.hud) } else { toggle.toggleStyle(.switch) }
    }

    private enum FontRole { case body, micro }

    private func body(_ role: FontRole) -> Font {
        switch (isHUD, role) {
        case (true, .body): HUDFont.body
        case (true, .micro): HUDFont.micro
        case (false, .body): .body
        case (false, .micro): .caption
        }
    }
}
