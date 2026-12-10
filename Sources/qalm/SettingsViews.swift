import AppKit
import QalmCore
import SwiftUI

struct SettingsRoot: View {
    let env: ShellEnvironment
    @Bindable var nav: SettingsNav
    let permissions: PermissionsModel
    let shortcuts: ShortcutsModel
    let loginItem: LoginItemModel
    let switches: FeatureSwitchWatcher
    /// Builds each feature pane once per switch flip.
    let paneHost: FeaturePaneHost<AnyView>
    /// Features that have a settings pane (known when the window opens).
    let paneFeatures: Set<FeatureID>

    static let size = CGSize(width: 820, height: 580)

    /// Features in sidebar order after General, Shortcuts and Claude.
    private static let featureOrder: [FeatureID] = [
        .launcher, .windows, .clipboard, .island, .telemetry, .sensors, .scale, .capture, .control, .time,
        .autopilot, .automations,
    ]

    /// The panes shown in the sidebar: the shell's own, and every feature pane that has a view
    /// (Telemetry always, for the shell's history switch). A feature whose pane arrives later
    /// (for example Island & Menu Bar, Time) appears as soon as its module returns a view.
    private var panes: [SettingsTab] {
        var list: [SettingsTab] = [.general, .shortcuts, .claude]
        for id in Self.featureOrder where paneFeatures.contains(id) || id == .telemetry {
            list.append(.feature(id))
        }
        list.append(.about)
        return list
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsTab?>(get: { nav.tab }, set: { if let tab = $0 { nav.tab = tab } })) {
                ForEach(panes, id: \.self) { pane in
                    Label(pane.title, systemImage: pane.symbolName).tag(pane)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(nav.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(nav.tab)
                .navigationTitle(nav.tab.title)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    @ViewBuilder private func detail(_ pane: SettingsTab) -> some View {
        switch pane {
        case .general: GeneralPane(env: env, permissions: permissions, loginItem: loginItem, switches: switches)
        case .shortcuts: ShortcutsPane(env: env, model: shortcuts)
        case .claude:
            FeaturePaneFrame(id: .claude, env: env, switches: switches) {
                ClaudePane(env: env, permissions: permissions, featureView: paneHost.pane(for: .claude))
            }
        case .about: AboutPane(env: env)
        default:
            if let id = pane.feature {
                FeaturePaneFrame(id: id, env: env, switches: switches) {
                    // Every feature pane is already one grouped Form; nothing wraps it again.
                    if let view = paneHost.pane(for: id) {
                        view
                    } else {
                        Form { Text("This feature has no other settings yet.").foregroundStyle(.secondary) }
                            .formStyle(.grouped)
                    }
                }
            }
        }
    }

    /// The pane a feature builds now. Built per selection (and again after its switch flips),
    /// never kept from an earlier moment. Several modules can share one ID (Autopilot); the last view wins.
    static func featureView(_ id: FeatureID, env: ShellEnvironment) -> AnyView? {
        for feature in env.features.reversed() where type(of: feature).id == id {
            if let view = feature.makeSettingsView() { return view }
        }
        return nil
    }
}

/// Every feature pane: the "Use <feature>" switch on top, then the pane, rebuilt when the switch flips.
struct FeaturePaneFrame<Content: View>: View {
    let id: FeatureID
    let env: ShellEnvironment
    let switches: FeatureSwitchWatcher
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            FeatureSwitchRow(id: id, title: "Use \(id.plainName)", env: env, switches: switches)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(switches.revision(id))
        }
    }
}

/// One feature's on/off switch with a one-line description and a note on what it needs. Used in
/// General and at the top of each pane. Switching Claude off while a chat is open asks first.
struct FeatureSwitchRow: View {
    let id: FeatureID
    let title: String
    let env: ShellEnvironment
    let switches: FeatureSwitchWatcher
    @State private var on: Bool
    @State private var confirmOff = false

    init(id: FeatureID, title: String, env: ShellEnvironment, switches: FeatureSwitchWatcher) {
        self.id = id
        self.title = title
        self.env = env
        self.switches = switches
        _on = State(initialValue: env.context.settings.get(.featureEnabled(id)))
    }

    private var settings: any SettingsStoring { env.context.settings }

    private var unsavedWork: String? {
        (env.features.first { type(of: $0).id == id } as? HasUnsavedWork)?.unsavedWorkDescription
    }

    private var dependencyNote: String? {
        if id == .sensors { return "Turning this off leaves Mac Stats, the Trackpad Scale and the Island's live values with nothing to show." }
        guard id.needsSensors else { return nil }
        return settings.get(.featureEnabled(.sensors))
            ? "Needs Sensors."
            : "Needs Sensors, which is switched off, so this has nothing to show."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { on }, set: { new in
                if !new, unsavedWork != nil { confirmOff = true } else { apply(new) }
            }))
            Text(id.summary).font(.caption).foregroundStyle(.secondary)
            if let dependencyNote {
                Text(dependencyNote).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: switches.revision(id)) { _, _ in on = settings.get(.featureEnabled(id)) }
        .onChange(of: switches.revision(.sensors)) { _, _ in }
        .confirmationDialog("Switch off \(id.plainName)?", isPresented: $confirmOff) {
            Button("Switch Off", role: .destructive) { apply(false) }
            Button("Keep On", role: .cancel) {}
        } message: {
            Text(unsavedWork ?? "")
        }
    }

    private func apply(_ value: Bool) {
        on = value
        settings.set(.featureEnabled(id), value)
    }
}

extension FeatureID {
    /// The name Settings shows (the setting keys never change); same as `displayName`.
    var plainName: String { displayName }

    /// Needs the Sensors feature to have anything to show.
    var needsSensors: Bool { self == .island || self == .telemetry || self == .scale }

    /// One plain line on what the feature does.
    var summary: String {
        switch self {
        case .launcher: "A command bar to open apps and files and get quick answers."
        case .claude: "Chat with Claude and ask it about text you select."
        case .windows: "Snap and switch windows from the keyboard."
        case .clipboard: "Remembers what you copy so you can find it again."
        case .island: "Timers and now playing around the notch, and a few live values in the menu bar."
        case .telemetry: "A live dashboard of your Mac: battery, power, temperatures, memory and more."
        case .scale: "Weigh small things on the trackpad."
        case .capture: "Keep snippets and read text from anywhere on the screen."
        case .control: "Quick commands such as lock, sleep, keep awake and volume."
        case .time: "Timers, a stopwatch, focus sessions and your schedule."
        case .autopilot: "Lets Claude carry out longer tasks on your Mac, with your approval."
        case .automations: "Rules that do something when an event happens on your Mac."
        case .sensors: "Reads your Mac's battery, power and temperature for the features that show them."
        }
    }
}

extension SettingsPane {
    /// The feature whose pane this is, if any.
    var feature: FeatureID? { FeatureID.allCases.first { SettingsPane.feature($0) == self } }

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .about: "About"
        default: feature?.plainName ?? rawValue.capitalized
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        default: feature?.symbolName ?? "square"
        }
    }
}

extension GeneralPane {
    /// Every use, in plain words (also on the Claude pane).
    static let screenRecordingDetail = "Used to send a screenshot to Claude, show window previews, and read text from the screen. macOS applies a new grant after qalm restarts."
}

struct GeneralPane: View {
    let env: ShellEnvironment
    let permissions: PermissionsModel
    let loginItem: LoginItemModel
    let switches: FeatureSwitchWatcher

    var body: some View {
        Form {
            Section("Instruments") {
                InstrumentsToggle(settings: env.context.settings)
            }
            Section("Startup") {
                LoginItemToggle(model: loginItem)
            }
            Section("Feedback") {
                SettingToggle(title: "Trackpad haptics", detail: "Only for your own actions, such as a snap or a tare.",
                              key: .appearanceHaptics, settings: env.context.settings)
            }
            Section("Features") {
                ForEach(FeatureID.allCases, id: \.self) { id in
                    FeatureSwitchRow(id: id, title: id.plainName, env: env, switches: switches)
                }
                Text("Switching a feature off releases its shortcuts and stops its work right away.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Permissions") {
                PermissionRow(title: "Accessibility",
                              detail: "Needed for window snapping, the window switcher, pasting and selected-text actions.",
                              granted: permissions.accessibility,
                              grant: { permissions.request(.accessibility) })
                PermissionRow(title: "Screen Recording",
                              detail: Self.screenRecordingDetail,
                              granted: permissions.screenRecording,
                              optional: true,
                              needsRelaunch: permissions.screenRecordingAsked,
                              grant: { permissions.request(.screenRecording) },
                              relaunch: { permissions.quitAndReopen() })
                Button("Show Setup Guide…") { env.showOnboarding(OnboardingProgress.resumeStep(env.context.settings)) }
            }
        }
        .formStyle(.grouped)
    }
}

/// "Show instruments": hides or brings back Mac Stats, Sensors, Trackpad Scale and the menu bar
/// readout in one step. The Island is not part of it.
struct InstrumentsToggle: View {
    let settings: any SettingsStoring
    @State private var shown: Bool
    @State private var token: ObservationToken?

    init(settings: any SettingsStoring) {
        self.settings = settings
        _shown = State(initialValue: Instruments.isShown(settings))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Show instruments", isOn: Binding(get: { shown }, set: { new in
                shown = new
                Instruments.setShown(new, settings: settings)
            }))
            Text("Mac Stats, Sensors, Trackpad Scale and the menu bar readout. Turning this off hides them all; turning it on brings back exactly what you had. The Island is not affected.")
                .font(.caption).foregroundStyle(.secondary)
        }
        // Any covered switch, the readout included, turned on by hand clears the hidden state.
        .onAppear { token = settings.observe(Instruments.hiddenKey) { shown = !$0 } }
        .onDisappear { token?.cancel(); token = nil }
    }
}

struct ShortcutsPane: View {
    let env: ShellEnvironment
    @Bindable var model: ShortcutsModel
    @State private var pendingPreset: HotkeyPreset?

    /// Only people who upgraded from an earlier version have an old set to go back to.
    private var offersOldShortcuts: Bool { env.context.settings.get(.hotkeyBindingsV1Backup) != nil }

    var body: some View {
        Form {
            Section {
                HStack {
                    if offersOldShortcuts {
                        Menu("Default shortcuts") {
                            ForEach(HotkeyPreset.allCases) { preset in
                                Button(preset == .v2 ? "Current defaults" : "Old shortcuts (from before)") {
                                    pendingPreset = preset
                                }
                            }
                        }
                        .fixedSize()
                        .disabled(env.center == nil)
                    } else {
                        Button("Reset All to Default Shortcuts") { pendingPreset = .v2 }
                            .disabled(env.center == nil)
                    }
                    Spacer()
                    Button("Show Cheat Sheet") { env.showCheatSheet() }
                }
                Text(offersOldShortcuts
                     ? "This replaces every shortcut you changed. \"Current defaults\" puts every action on its standard key; \"Old shortcuts\" brings back the keys from before, so ⌃⌥D stays First Third and the Mac Stats dashboard has no shortcut."
                     : "This puts every shortcut you changed back on its standard key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(FeatureID.allCases, id: \.self) { feature in
                let rows = model.rows(for: feature)
                if !rows.isEmpty {
                    Section(feature.plainName) {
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
                Text("Click a shortcut, then press the new combination. Delete clears it, Esc cancels. qalm refuses shortcuts macOS or another qalm shortcut already uses, and keeps the old one. \"Let these apps keep this shortcut\" (the arrow button) releases one shortcut to the apps you pick, so their own key keeps working there; excluded apps get every shortcut back.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("In Excel, ⌃⌥Return is also a secondary key for a new line in a cell. Excel's own ⌥Return keeps doing that, so maximize is not passed through in Excel by default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(pendingPreset.map { $0 == .v2 ? "Reset to the default shortcuts?" : "Go back to the old shortcuts?" } ?? "",
                            isPresented: Binding(get: { pendingPreset != nil }, set: { if !$0 { pendingPreset = nil } }),
                            presenting: pendingPreset) { preset in
            Button("Replace My Shortcuts", role: .destructive) {
                env.center?.applyPreset(preset)
                model.reload()
            }
            Button("Cancel", role: .cancel) {}
        } message: { preset in
            Text(preset == .v1Legacy
                 ? "Every shortcut you changed is replaced by the old set. ⌃⌥D becomes First Third again, so the Mac Stats dashboard has no shortcut."
                 : "Every shortcut you changed goes back to its standard key.")
        }
    }
}

struct ClaudePane: View {
    let env: ShellEnvironment
    let permissions: PermissionsModel
    let featureView: AnyView?
    @State private var model: String
    @State private var keyModel: APIKeyDraftModel

    /// The chat models, from `ClaudeModel.chatModels` (no model id literals here).
    private static let models: [(name: String, id: String)] = ClaudeModel.chatModels.map { ($0.settingsTitle, $0.rawValue) }

    init(env: ShellEnvironment, permissions: PermissionsModel, featureView: AnyView?) {
        self.env = env
        self.permissions = permissions
        self.featureView = featureView
        _model = State(initialValue: env.context.settings.get(.claudeModel))
        _keyModel = State(initialValue: APIKeyDraftModel(secrets: env.context.secrets))
    }

    var body: some View {
        Form {
            Section("API key") {
                APIKeyField(model: keyModel)
            }
            Section("Permissions") {
                PermissionRow(title: "Screen Recording",
                              detail: "Lets you send a screenshot with a message. macOS applies a new grant after qalm restarts.",
                              granted: permissions.screenRecording,
                              optional: true,
                              needsRelaunch: permissions.screenRecordingAsked,
                              grant: { permissions.request(.screenRecording) },
                              relaunch: { permissions.quitAndReopen() })
                PermissionRow(title: "Accessibility",
                              detail: "Lets Claude read the text you select. Chat works without it.",
                              granted: permissions.accessibility,
                              optional: true,
                              grant: { permissions.request(.accessibility) })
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

struct AboutPane: View {
    let env: ShellEnvironment
    @State private var confirmReset = false
    @State private var confirmRemove = false

    private var dataDirectory: URL { env.context.settingsDirectory }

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
                LabeledContent("API key", value: "Your Mac's Keychain")
                Button("Reveal Data Folder") { Self.revealDataFolder(dataDirectory) }
            }
            Section("Start over or remove") {
                Button("Reset All Settings…") { confirmReset = true }
                Text("Puts options, shortcuts and switches back to their defaults. Kept: \(Self.keptList).")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Remove All qalm Data…", role: .destructive) { confirmRemove = true }
                Text("Moves qalm's settings and history to the Trash and deletes the saved API key, then quits qalm. To fully uninstall, also drag qalm to the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset All Settings", role: .destructive, action: resetAll)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Options, shortcuts and switches go back to their defaults. Kept: \(Self.keptList).")
        }
        .sheet(isPresented: $confirmRemove) {
            RemoveDataSheet(onRemove: removeAll)
        }
    }

    /// What Reset All Settings leaves alone, in plain words (see `SettingsReset.kept`).
    private static let keptList = "your API key, clipboard history with its on/off switch, privacy choices, pause and retention, quicklinks, calculator history, recent emoji and colors, pinned currencies, script folders and approvals, command bar suggestions, timers and focus history, scale calibration, today's Background Tasks spending, and the Automations pause"

    private func resetAll() {
        (env.context.settings as? SettingsStore)?.resetAll(keeping: SettingsReset.kept)
    }

    private func removeAll() { DataRemoval.quitAndRemove(env: env) }

    private static func revealDataFolder(_ directory: URL) {
        let folder = directory
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            NSWorkspace.shared.open(folder.deletingLastPathComponent())
        }
    }
}

private extension ClaudeModel {
    /// The Settings > Claude picker title.
    var settingsTitle: String {
        switch self {
        case .opus: "Claude Opus 5.5 (default)"
        case .haiku: "Claude Haiku 5.5 (faster)"
        case .sonnet: "Claude Sonnet 5.5"
        }
    }
}

/// Asks the user to type "remove" before qalm moves its data to the Trash and quits. Cancel is the
/// default button; Esc and Command-W cancel too.
private struct RemoveDataSheet: View {
    let onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remove all qalm data?").font(.headline)
            Text("qalm quits, then moves everything it keeps on this Mac to the Trash (settings, clipboard history, scripts, snippets, window layouts, automations, task logs and temporary files), so you can put it back from there. Your saved API key is deleted and qalm stops opening at login.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Type \(AppDataRemoval.confirmationWord) to continue.").foregroundStyle(.secondary)
            TextField("", text: $typed, prompt: Text(AppDataRemoval.confirmationWord))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Type remove to confirm")
            HStack {
                Spacer()
                Button("Remove Data and Quit", role: .destructive) {
                    dismiss()
                    onRemove()
                }
                .disabled(!AppDataRemoval.confirmationMatches(typed))
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.defaultAction)   // Cancel is what Return presses (AppDataRemoval.sheetDefaultButton)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background {
            // Esc and Command-W close the sheet without removing anything. They sit in the
            // background so they take no space.
            Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            Button("") { dismiss() }.keyboardShortcut("w", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
    }
}
