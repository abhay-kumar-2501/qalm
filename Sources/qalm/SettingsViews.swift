import AppKit
import QalmCore
import SwiftUI

struct SettingsRoot: View {
    let env: ShellEnvironment
    @Bindable var nav: SettingsNav
    let permissions: PermissionsModel
    let shortcuts: ShortcutsModel
    let loginItem: LoginItemModel
    let featureViews: [FeatureID: AnyView]

    static let size = CGSize(width: 820, height: 580)

    /// Features in sidebar order after General, Appearance, Shortcuts and Claude.
    private static let featureOrder: [FeatureID] = [
        .launcher, .windows, .clipboard, .island, .telemetry, .sensors, .scale, .capture, .control, .time,
        .autopilot, .automations,
    ]

    /// v1 feature views are bare rows the shell wraps in a form; v2 feature views are whole panes.
    private static let v1Features: Set<FeatureID> = [.launcher, .windows, .clipboard]

    /// The panes shown in the sidebar: the shell's own, and every feature pane that has a view
    /// (Telemetry always, for the shell's history switch). A feature whose pane arrives later
    /// (for example Island & Menu Bar, Time) appears as soon as its module returns a view.
    private var panes: [SettingsTab] {
        var list: [SettingsTab] = [.general, .appearance, .shortcuts, .claude]
        for id in Self.featureOrder where featureViews[id] != nil || id == .telemetry {
            list.append(.feature(id))
        }
        list.append(.about)
        return list
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<SettingsTab?>(get: { nav.tab }, set: { if let tab = $0 { nav.tab = tab } })) {
                ForEach(panes, id: \.self) { pane in
                    Label(pane.title, systemImage: pane.symbolName).tag(pane)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 200)
            Divider()
            detail(nav.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(nav.tab)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    @ViewBuilder private func detail(_ pane: SettingsTab) -> some View {
        switch pane {
        case .general: GeneralPane(env: env, permissions: permissions, loginItem: loginItem)
        case .appearance: AppearancePane(env: env)
        case .shortcuts: ShortcutsPane(env: env, model: shortcuts)
        case .claude: ClaudePane(env: env, permissions: permissions, featureView: featureViews[.claude])
        case .telemetry: TelemetryPane(env: env, featureView: featureViews[.telemetry])
        case .about: AboutPane()
        default:
            if let id = pane.feature, let view = featureViews[id] {
                if Self.v1Features.contains(id) {
                    Form { view }.formStyle(.grouped)
                } else {
                    view
                }
            } else {
                FeaturePlaceholderPane(env: env, feature: pane.feature)
            }
        }
    }
}

extension SettingsPane {
    /// The feature whose pane this is, if any.
    var feature: FeatureID? { FeatureID.allCases.first { SettingsPane.feature($0) == self } }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .shortcuts: "Shortcuts"
        case .about: "About"
        default: feature?.displayName ?? rawValue.capitalized
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        default: feature?.symbolName ?? "square"
        }
    }
}

/// A feature pane whose view has not arrived yet (the feature returns no Settings view): its switch.
struct FeaturePlaceholderPane: View {
    let env: ShellEnvironment
    let feature: FeatureID?

    var body: some View {
        Form {
            if let feature {
                Section(feature.displayName) {
                    SettingToggle(title: "Use \(feature.displayName)", key: .featureEnabled(feature), settings: env.context.settings)
                    Text("This feature has no other settings yet.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Settings > Telemetry (spec 11.1): the feature's own pane (dashboard window level, charge
/// advisor) and the shell's "keep history in the background" switch, which the hub reads.
struct TelemetryPane: View {
    let env: ShellEnvironment
    let featureView: AnyView?

    var body: some View {
        VStack(spacing: 0) {
            if let featureView { featureView }
            Form {
                Section("History") {
                    SettingToggle(title: "Keep history in the background",
                                  detail: "On: the dashboard opens with the last 10 minutes of the core readings already drawn, sampled every 5 seconds and kept in memory only. Off: history starts when the dashboard opens.",
                                  key: .telemetryKeepHistory, settings: env.context.settings)
                }
            }
            .formStyle(.grouped)
            .frame(height: featureView == nil ? nil : 150)
            .scrollDisabled(featureView != nil)
        }
    }
}

struct GeneralPane: View {
    let env: ShellEnvironment
    let permissions: PermissionsModel
    let loginItem: LoginItemModel

    var body: some View {
        Form {
            Section("Startup") {
                LoginItemToggle(model: loginItem)
            }
            Section("Features") {
                ForEach(FeatureID.allCases, id: \.self) { id in
                    SettingToggle(title: id.displayName, key: .featureEnabled(id), settings: env.context.settings)
                }
                Text("Switching a feature off releases its shortcuts and stops its work straight away.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Permissions") {
                PermissionRow(title: "Accessibility",
                              detail: "Needed for window snapping, the window switcher, pasting and selected-text actions.",
                              granted: permissions.accessibility,
                              grant: { permissions.request(.accessibility) },
                              openSettings: { permissions.openSettings(.accessibility) })
                PermissionRow(title: "Screen Recording",
                              detail: "Only for sending a screenshot to Claude. macOS may ask you to reopen qalm after granting it.",
                              granted: permissions.screenRecording,
                              optional: true,
                              grant: { permissions.request(.screenRecording) },
                              openSettings: { permissions.openSettings(.screenRecording) })
                Button("Show Setup Guide…") { env.showOnboarding(.welcome) }
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutsPane: View {
    let env: ShellEnvironment
    @Bindable var model: ShortcutsModel
    @State private var pendingPreset: HotkeyPreset?

    var body: some View {
        Form {
            Section {
                HStack {
                    Menu("Preset") {
                        ForEach(HotkeyPreset.allCases) { preset in
                            Button(preset.title) { pendingPreset = preset }
                        }
                    }
                    .fixedSize()
                    .disabled(env.center == nil)
                    Spacer()
                    Button("Show Cheat Sheet") { env.showCheatSheet() }
                }
                Text("A preset replaces every shortcut you changed. \(HotkeyPreset.v2.title) puts every action on its default; \(HotkeyPreset.v1Legacy.title) brings back the v1 keys, so ⌃⌥D stays First Third and the telemetry dashboard has no shortcut.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(FeatureID.allCases, id: \.self) { feature in
                let rows = model.rows(for: feature)
                if !rows.isEmpty {
                    Section(feature.displayName) {
                        ForEach(rows) { row in
                            ShortcutRow(row: row, model: model, settings: env.context.settings)
                        }
                    }
                }
            }
            Section("Excluded apps") {
                ExclusionList(settings: env.context.settings)
            }
            Section {
                Text("Click a shortcut, then press the new combination. Delete clears it, Esc cancels. qalm refuses shortcuts macOS or another qalm shortcut already uses, and keeps the old one. \"Pass through\" releases one shortcut to the apps you pick, so their own key keeps working there; excluded apps get every shortcut back.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("In Excel, ⌃⌥Return is also a secondary key for a new line in a cell. Excel's own ⌥Return keeps doing that, so maximize is not passed through in Excel by default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(pendingPreset.map { "Use the \($0.title) preset?" } ?? "",
                            isPresented: Binding(get: { pendingPreset != nil }, set: { if !$0 { pendingPreset = nil } }),
                            presenting: pendingPreset) { preset in
            Button("Replace My Shortcuts", role: .destructive) {
                env.center?.applyPreset(preset)
                model.reload()
            }
            Button("Cancel", role: .cancel) {}
        } message: { preset in
            Text(preset == .v1Legacy
                 ? "Every shortcut you changed is replaced by the v1 layout. ⌃⌥D becomes First Third again, so the telemetry dashboard has no shortcut."
                 : "Every shortcut you changed goes back to its qalm v2 default.")
        }
    }
}

struct ClaudePane: View {
    let env: ShellEnvironment
    let permissions: PermissionsModel
    let featureView: AnyView?
    @State private var model: String

    private static let models: [(name: String, id: String)] = [
        ("Claude Opus 5.5 (default)", "claude-opus-5-5"),
        ("Claude Haiku 5.5 (faster)", "claude-haiku-5-5"),
    ]

    init(env: ShellEnvironment, permissions: PermissionsModel, featureView: AnyView?) {
        self.env = env
        self.permissions = permissions
        self.featureView = featureView
        _model = State(initialValue: env.context.settings.get(.claudeModel))
    }

    var body: some View {
        Form {
            Section("API key") {
                APIKeyField(secrets: env.context.secrets)
            }
            Section("Model") {
                Picker("Default model", selection: Binding(get: { model }, set: { newValue in
                    model = newValue
                    env.context.settings.set(.claudeModel, newValue)
                })) {
                    ForEach(Self.models, id: \.id) { Text($0.name).tag($0.id) }
                    if !Self.models.contains(where: { $0.id == model }) { Text(model).tag(model) }
                }
                Text("Selection actions use Haiku for short text regardless of this choice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Selected text") {
                SettingToggle(title: "Use the clipboard to read selected text when Accessibility cannot",
                              detail: "Off by default. When on, qalm briefly presses ⌘C, then restores your clipboard exactly; clipboard history does not record it.",
                              key: .claudeCopyFallback, settings: env.context.settings)
            }
            if let featureView {
                Section("More") { featureView }
            }
        }
        .formStyle(.grouped)
    }
}

/// Settings > Appearance (spec 5.5, 5.8, 11.1): the style, the motion and feedback switches, and
/// a live preview card in light and dark.
struct AppearancePane: View {
    let env: ShellEnvironment
    @State private var style: AppearanceStyle

    init(env: ShellEnvironment) {
        self.env = env
        _style = State(initialValue: env.context.settings.get(.appearanceStyle))
    }

    var body: some View {
        Form {
            Section("Style") {
                Picker("Panels", selection: Binding(get: { style }, set: { style = $0; env.context.settings.set(.appearanceStyle, $0) })) {
                    Text("qalm: calm and frosted, follows light and dark").tag(AppearanceStyle.hud)
                    Text("System: the plain macOS material of qalm v1").tag(AppearanceStyle.system)
                }
                .pickerStyle(.radioGroup)
                Text("Panels opened from now on use the new style; open ones change the next time they open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Motion and feedback") {
                SettingToggle(title: "Ripples", detail: "A ring leaves the point of an action or a new event, once. Never shown with Reduce Motion.",
                              key: .appearanceRipple, settings: env.context.settings)
                SettingToggle(title: "Breathing", detail: "Something running or waiting for you breathes a few times, then rests. Never shown with Reduce Motion.",
                              key: .appearanceBreathing, settings: env.context.settings)
                SettingToggle(title: "Trackpad haptics", detail: "Only for your own actions, such as a snap or a tare.",
                              key: .appearanceHaptics, settings: env.context.settings)
                SettingToggle(title: "Sounds", detail: "Three soft synthesised sounds. Off by default.",
                              key: .appearanceSound, settings: env.context.settings)
            }
            Section("Preview") {
                HStack(spacing: HUDMetrics.cardGap) {
                    AppearancePreviewCard(style: style).environment(\.colorScheme, .light)
                    AppearancePreviewCard(style: style).environment(\.colorScheme, .dark)
                }
                .hudEnvironment(env.context.hud)
                Text("Light and dark: qalm follows the system appearance. Reduce Motion, Increase Contrast and Reduce Transparency in System Settings › Accessibility › Display apply as well.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// A small panel drawn with the live tokens, so the preview is the real thing.
struct AppearancePreviewCard: View {
    let style: AppearanceStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusPanel, style: .continuous)
        VStack(alignment: .leading, spacing: HUDMetrics.grid * 2) {
            HUDHeader(title: scheme == .dark ? "Dark" : "Light", stateChip: .system(.normal))
            HStack(spacing: HUDMetrics.cardGap) {
                HUDReadout(label: "CPU", value: "12", unit: "%", spokenUnit: "percent")
                HUDReadout(label: "Power", value: "8.4", unit: "W", spokenUnit: "watts")
                HUDReadout(label: "SoC", value: "61", unit: "°C", spokenUnit: "degrees Celsius", state: .caution)
            }
            .padding(.horizontal, HUDMetrics.cardPadding)
            HUDBarGauge(level: 0.62, label: "Memory")
                .padding(.horizontal, HUDMetrics.cardPadding)
            HStack(spacing: 4) {
                HUDKeycap("⌃", compact: true)
                HUDKeycap("⌥", compact: true)
                HUDKeycap("D", compact: true)
                Text("dashboard").font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            }
            .padding(.horizontal, HUDMetrics.cardPadding)
            .padding(.bottom, HUDMetrics.cardPadding)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if style == .system || rendering.opaqueBackground {
                shape.fill(style == .system ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(HUDColor.panel))
            } else {
                shape.fill(HUDColor.canvas)
                shape.fill(HUDColor.panel.opacity(scheme == .dark ? HUDMetrics.panelBackgroundOpacityDark : HUDMetrics.panelBackgroundOpacity))
            }
        }
        .overlay(shape.strokeBorder(rendering.accessibility.increaseContrast ? HUDColor.hcLine : HUDColor.hairline,
                                    lineWidth: HUDMetrics.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview, \(scheme == .dark ? "dark" : "light") appearance")
    }
}

struct AboutPane: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("qalm", value: version)
            }
            Section("Where qalm keeps things") {
                LabeledContent("Settings and history", value: "~/Library/Application Support/qalm/")
                LabeledContent("API key", value: "Login Keychain, service dev.qalm.qalm")
                Button("Reveal Data Folder") { Self.revealDataFolder() }
            }
            Section("Complete removal") {
                Text("""
                1. Quit qalm and turn off Open at login (General tab).
                2. Delete qalm.app.
                3. Delete the Keychain item: security delete-generic-password -s dev.qalm.qalm
                4. Delete the folder ~/Library/Application Support/qalm
                5. Optional: tccutil reset All dev.qalm.qalm to clear the permission entries.
                """)
                .font(.callout)
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }

    private static func revealDataFolder() {
        let folder = SettingsStore.defaultDirectory
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            NSWorkspace.shared.open(folder.deletingLastPathComponent())
        }
    }
}
