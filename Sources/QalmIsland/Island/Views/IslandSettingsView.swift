import AppKit
import ApplicationServices
import Observation
import QalmCore
import SwiftUI

/// Backs the Island part of Settings > Island & Menu Bar (spec 11.1). Reads and writes the
/// settings store and follows changes made elsewhere.
@MainActor @Observable final class IslandSettingsModel {
    private(set) var visible: Bool
    private(set) var display: IslandDisplayMode
    private(set) var expandOn: IslandExpandOn
    private(set) var rightGlyph: IslandIdleGlyph
    private(set) var pillWhenIdle: Bool
    private(set) var hideWhileSharing: Bool
    private(set) var quietInFocus: Bool
    /// `island.readoutInIsland`, default on.
    private(set) var readoutInIsland: Bool
    /// `island.liveMusicWaveform`, default off.
    private(set) var liveMusicWaveform: Bool
    /// qalm may read other apps' menus (Accessibility), so wings never cover a menu title.
    private(set) var accessibilityTrusted: Bool
    @ObservationIgnored private let isTrusted: @MainActor () -> Bool
    private(set) var kinds: [ActivityKind: Bool] = [:]
    /// `system.focus` exists (open point 5); otherwise "Stay quiet during Focus" and the Focus switch are hidden.
    private(set) var focusAvailable: Bool
    /// Whether qalm may post notifications (alerts and automations fall back to them when the
    /// Island cannot be seen); nil until read, or without a notifier.
    private(set) var notifications: IslandNotificationAccess?

    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private let notifier: (any IslandNotifying)?
    @ObservationIgnored private var tokens: [ObservationToken] = []

    /// Which Activities switches to list; nil lists every switchable kind (the full app).
    @ObservationIgnored private let allowedKinds: [ActivityKind]?
    /// Which metrics a pin may show; nil allows any (the full app).
    @ObservationIgnored private let pinnableMetrics: Set<MetricID>?

    init(context: AppContext, notifier: (any IslandNotifying)? = nil, activityKinds: [ActivityKind]? = nil,
         pinnableMetrics: Set<MetricID>? = nil,
         isTrusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() }) {
        self.context = context
        allowedKinds = activityKinds
        self.pinnableMetrics = pinnableMetrics
        self.notifier = notifier
        self.isTrusted = isTrusted
        accessibilityTrusted = isTrusted()
        let s = context.settings
        visible = s.get(.islandVisible)
        display = s.get(.islandDisplay)
        expandOn = s.get(.islandExpandOn)
        rightGlyph = s.get(.islandRightGlyph)
        pillWhenIdle = s.get(.islandPillWhenIdle)
        hideWhileSharing = s.get(.islandHideWhileSharing)
        quietInFocus = s.get(.islandQuietInFocus)
        readoutInIsland = s.get(.islandReadoutInIsland)
        liveMusicWaveform = s.get(.islandLiveMusicWaveform)
        focusAvailable = context.sensors.descriptor(IslandFocusSource.metric) != nil
        for kind in ActivityKind.allCases { kinds[kind] = s.get(.islandKindEnabled(kind)) }
        tokens = [
            s.observe(.islandVisible) { [weak self] in self?.visible = $0 },
            s.observe(.islandDisplay) { [weak self] in self?.display = $0 },
            s.observe(.islandExpandOn) { [weak self] in self?.expandOn = $0 },
            s.observe(.islandRightGlyph) { [weak self] in self?.rightGlyph = $0 },
            s.observe(.islandPillWhenIdle) { [weak self] in self?.pillWhenIdle = $0 },
            s.observe(.islandHideWhileSharing) { [weak self] in self?.hideWhileSharing = $0 },
            s.observe(.islandQuietInFocus) { [weak self] in self?.quietInFocus = $0 },
            s.observe(.islandReadoutInIsland) { [weak self] in self?.readoutInIsland = $0 },
            s.observe(.islandLiveMusicWaveform) { [weak self] in self?.liveMusicWaveform = $0 },
            context.sensors.observeCatalog { [weak self] in
                guard let self else { return }
                self.focusAvailable = self.context.sensors.descriptor(IslandFocusSource.metric) != nil
            },
        ]
        for kind in ActivityKind.allCases {
            tokens.append(s.observe(.islandKindEnabled(kind)) { [weak self] in self?.kinds[kind] = $0 })
        }
        // The Menus row follows a grant made in System Settings while this is open.
        tokens.append(context.permissions.observe { [weak self] permission, status in
            guard permission == .accessibility else { return }
            self?.accessibilityTrusted = status == .granted
        })
        let center = NotificationCenter.default
        nonisolated(unsafe) let active = center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccessibility() }
        }
        tokens.append(ObservationToken { center.removeObserver(active) })
    }

    func refreshAccessibility() { accessibilityTrusted = isTrusted() }

    /// The Menus row's button: macOS's own Accessibility prompt the first time, System Settings after.
    func allowAccessibility() { context.permissions.request(.accessibility) }
    func openAccessibilitySettings() { context.permissions.openSystemSettings(for: .accessibility) }

    /// The readouts shown like the system's own: volume (and output, microphone) and brightness.
    static let readoutKinds: [ActivityKind] = [.audio, .brightness]

    /// Brightness exists only where the Mac reads a built-in display's brightness; with none (a
    /// desktop Mac with an external display) its switch is hidden, not shown dead.
    var brightnessSupported: Bool { context.sensors.descriptor(IslandBrightnessSource.events) != nil }
    var shownReadoutKinds: [ActivityKind] {
        Self.readoutKinds.filter { $0 != .brightness || brightnessSupported }
    }

    var switchableKinds: [ActivityKind] { IslandKinds.switchable(focusAvailable: focusAvailable) }
    /// The other activity kinds, after the readouts.
    var activityKinds: [ActivityKind] {
        let others = switchableKinds.filter { !Self.readoutKinds.contains($0) }
        guard let allowedKinds else { return others }
        return allowedKinds.filter(others.contains)
    }

    /// The metric pinned to the Island from the Telemetry inspector, if any, and only if this app
    /// may show it (`IslandPinning`): the Island-only app lists only the Island's own metrics.
    var pinnedMetric: MetricID? { IslandPinning.effective(rightGlyph, allowed: pinnableMetrics).metric }

    func title(_ glyph: IslandIdleGlyph) -> String {
        glyph.title(metricTitle: glyph.metric.flatMap { context.sensors.descriptor($0)?.title })
    }

    func setVisible(_ on: Bool) { context.settings.set(.islandVisible, on) }
    func setDisplay(_ mode: IslandDisplayMode) { context.settings.set(.islandDisplay, mode) }
    func setExpandOn(_ mode: IslandExpandOn) { context.settings.set(.islandExpandOn, mode) }
    func unpinMetric() { context.settings.set(.islandRightGlyph, .none) }
    func setPillWhenIdle(_ on: Bool) { context.settings.set(.islandPillWhenIdle, on) }
    func setHideWhileSharing(_ on: Bool) { context.settings.set(.islandHideWhileSharing, on) }
    func setReadoutInIsland(_ on: Bool) { context.settings.set(.islandReadoutInIsland, on) }
    func setQuietInFocus(_ on: Bool) { context.settings.set(.islandQuietInFocus, on) }
    /// On is the consent: macOS asks for System Audio Recording when music next plays.
    func setLiveMusicWaveform(_ on: Bool) { context.settings.set(.islandLiveMusicWaveform, on) }
    func isEnabled(_ kind: ActivityKind) -> Bool { kinds[kind] ?? true }
    func setEnabled(_ kind: ActivityKind, _ on: Bool) { context.settings.set(.islandKindEnabled(kind), on) }

    /// Reads whether notifications are allowed.
    func refreshNotifications() async {
        accessibilityTrusted = isTrusted()
        guard let notifier else { return }
        notifications = await notifier.access()
    }

    /// Shows macOS's permission prompt (the user clicked "Allow Notifications…", N6), so an
    /// automation's alert is not stuck waiting for a verb the user runs by hand.
    func allowNotifications() async {
        guard let notifier else { return }
        _ = await notifier.requestAccess()
        notifications = await notifier.access()
    }
}

/// Settings > Island & Menu Bar: native grouped form sections for the Island, then the menu bar
/// readout section.
struct IslandMenuBarSettingsView: View {
    let context: AppContext
    /// The menu bar readout section; nil hides it and the "readout in the Island" switch too.
    let readoutSection: AnyView?
    let showsLevelsPill: Bool
    /// The metrics a pin may show; nil allows any.
    let pinnableMetrics: Set<MetricID>?
    @State private var model: IslandSettingsModel

    init(context: AppContext, readoutSection: AnyView?, showsLevelsPill: Bool = true,
         activityKinds: [ActivityKind]? = nil, pinnableMetrics: Set<MetricID>? = nil,
         notifier: (any IslandNotifying)? = nil) {
        self.context = context
        self.readoutSection = readoutSection
        self.showsLevelsPill = showsLevelsPill
        self.pinnableMetrics = pinnableMetrics
        _model = State(initialValue: IslandSettingsModel(context: context, notifier: notifier,
                                                         activityKinds: activityKinds,
                                                         pinnableMetrics: pinnableMetrics))
    }

    /// Which optional sections the pane shows (a seam for tests, and the one place the rules live).
    struct Sections: Equatable {
        /// The "Show the readout in the Island" switch (needs the Island on and a menu bar readout).
        var readoutSwitch: Bool
        /// The menu bar readout section.
        var readoutSection: Bool
        /// The optional pill under the system pop-up.
        var levelsPill: Bool
        /// The Accessibility "let the Island see app menus" row (every configuration keeps it).
        var menus: Bool
    }

    static func sections(islandVisible: Bool, readout: Bool, levelsPill: Bool) -> Sections {
        Sections(readoutSwitch: islandVisible && readout, readoutSection: readout, levelsPill: levelsPill,
                 menus: islandVisible)
    }

    var sections: Sections {
        Self.sections(islandVisible: model.visible, readout: readoutSection != nil, levelsPill: showsLevelsPill)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show the Island around the notch", isOn: binding(model.visible, model.setVisible))
                if model.visible {
                    Picker("Display", selection: binding(model.display, model.setDisplay)) {
                        ForEach(IslandDisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle("Open details on hover", isOn: binding(model.expandOn == .hover) {
                        model.setExpandOn($0 ? .hover : .click)
                    })
                    if let metric = model.pinnedMetric {
                        LabeledContent("Pinned metric") {
                            HStack {
                                Text(model.title(.metric(metric))).foregroundStyle(.secondary)
                                Button("Unpin") { model.unpinMetric() }
                            }
                        }
                    }
                }
            } header: {
                Text("Island")
            } footer: {
                Text("On a display with a notch, the Island looks just like the notch when nothing is happening. It never blocks menu bar clicks or takes focus from your app. Hovering opens details only when the menu bar is showing and has room. Clicking always works.")
            }

            if sections.readoutSwitch {
                Section {
                    Toggle("Show the readout in the Island",
                           isOn: binding(model.readoutInIsland, model.setReadoutInIsland))
                } footer: {
                    Text(Self.readoutInIslandFooter)
                }
            }

            if sections.levelsPill {
                LevelsCompanionSettingsSection(settings: context.settings)
            }

            if model.visible {
                Section {
                    ForEach(model.shownReadoutKinds, id: \.self, content: kindToggle)
                } header: {
                    Text("Volume and brightness")
                } footer: {
                    Text("The Island shows these next to the macOS volume and brightness indicator. qalm never changes them or takes over their keys.")
                }

                Section("Activities") {
                    ForEach(model.activityKinds, id: \.self, content: kindToggle)
                }

                if sections.menus {
                    Section {
                        // On asks again (macOS's own flow); off opens System Settings, where it is revoked.
                        Toggle("Accessibility access", isOn: Binding(
                            get: { model.accessibilityTrusted },
                            set: { $0 ? model.allowAccessibility() : model.openAccessibilitySettings() }))
                    } header: {
                        Text("App menus")
                    } footer: {
                        Text(IslandAccessibility.why)
                    }
                }

                Section {
                    Toggle("Show live music waveform", isOn: binding(model.liveMusicWaveform, model.setLiveMusicWaveform))
                        .disabled(!model.isEnabled(.nowPlaying))
                    if let notices = Self.acknowledgementsURL {
                        LabeledContent("Open-source credits") {
                            Button("Show Acknowledgments") { NSWorkspace.shared.open(notices) }
                        }
                    }
                } footer: {
                    Text(Self.waveformFooter)
                }

                Section {
                    Toggle("Hide the Island from screen sharing",
                           isOn: binding(model.hideWhileSharing, model.setHideWhileSharing))
                    if model.focusAvailable {
                        Toggle("Stay quiet during Focus", isOn: binding(model.quietInFocus, model.setQuietInFocus))
                    }
                    Toggle("Keep the Island visible on displays without a notch",
                           isOn: binding(model.pillWhenIdle, model.setPillWhenIdle))
                } header: {
                    Text("Behavior")
                } footer: {
                    Text(behaviorFooter)
                }

                if let access = model.notifications {
                    Section {
                        LabeledContent("Notifications") {
                            switch access {
                            case .allowed:
                                Text("Allowed").foregroundStyle(.secondary)
                            case .notAsked:
                                Button("Allow Notifications…") { Task { await model.allowNotifications() } }
                            case .denied:
                                Text("Off").foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Notifications")
                    } footer: {
                        Text(Self.notificationsFooter(access))
                    }
                }
            }

            if sections.readoutSection, let readoutSection {
                Section {
                    readoutSection
                } header: {
                    Text(ReadoutSettingsCopy.header)
                } footer: {
                    Text(ReadoutSettingsCopy.footer)
                }
            }
        }
        .formStyle(.grouped)
        .hudEnvironment(context.hud)
        .task { await model.refreshNotifications() }
    }

    /// What the behavior switches do, under the section (not in parentheses in the switches).
    private var behaviorFooter: String {
        // Nothing about Focus here: this build has no Focus probe, and what "Stay quiet during
        // Focus" holds back (clipboard and window snap activity) is not part of this app.
        "qalm asks screen-sharing apps to leave the Island out, but some apps ignore this."
    }

    /// The third-party notices shipped in the app (`THIRD_PARTY_NOTICES.md`): the Now Playing
    /// helper's license and credits. nil outside an app bundle (tests, `swift run`).
    static var acknowledgementsURL: URL? {
        Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
    }

    /// The one-line why of the live waveform switch.
    static let waveformFooter = "The waveform follows how loud the music really is. macOS asks once for System Audio Recording and shows its recording indicator while the live waveform is running. qalm only measures loudness on this Mac and never records. When this is off, the Island shows a gentle animation."

    static let readoutInIslandFooter = "Frees the space beside the notch for live activities. While one is showing, open the Island to see the readout."

    static func notificationsFooter(_ access: IslandNotificationAccess) -> String {
        let why = "When the Island is hidden, qalm sends notifications for urgent events, such as a finished timer."
        return access == .denied ? why + " To get them, turn on notifications for qalm in System Settings > Notifications." : why
    }

    private func kindToggle(_ kind: ActivityKind) -> some View {
        Toggle(IslandKinds.title(kind), isOn: Binding(get: { model.isEnabled(kind) }, set: { model.setEnabled(kind, $0) }))
    }

    private func binding<V>(_ value: V, _ set: @escaping (V) -> Void) -> Binding<V> {
        Binding(get: { value }, set: { set($0) })
    }
}
