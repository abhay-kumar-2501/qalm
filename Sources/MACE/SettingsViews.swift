import AppKit
import MACECore
import SwiftUI

struct SettingsRoot: View {
    let env: ShellEnvironment
    @Bindable var nav: SettingsNav
    let permissions: PermissionsModel
    let shortcuts: ShortcutsModel
    let loginItem: LoginItemModel
    let featureViews: [FeatureID: AnyView]

    var body: some View {
        TabView(selection: $nav.tab) {
            GeneralPane(env: env, permissions: permissions, loginItem: loginItem)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ShortcutsPane(env: env, model: shortcuts)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)
            ClaudePane(env: env, permissions: permissions, featureView: featureViews[.claude])
                .tabItem { Label("Claude", systemImage: FeatureID.claude.symbolName) }
                .tag(SettingsTab.claude)
            ForEach([FeatureID.launcher, .windows, .clipboard], id: \.self) { id in
                if let view = featureViews[id] {
                    Form { view }
                        .formStyle(.grouped)
                        .tabItem { Label(id.displayName, systemImage: id.symbolName) }
                        .tag(SettingsTab.feature(id))
                }
            }
            AboutPane()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .frame(width: 640, height: 560)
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
                              detail: "Only for sending a screenshot to Claude. macOS may ask you to reopen MACE after granting it.",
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

    var body: some View {
        Form {
            ForEach(FeatureID.allCases, id: \.self) { feature in
                let rows = model.rows(for: feature)
                if !rows.isEmpty {
                    Section(feature.displayName) {
                        ForEach(rows) { row in
                            ShortcutRow(row: row, model: model)
                        }
                    }
                }
            }
            Section("Excluded apps") {
                ExclusionList(settings: env.context.settings)
            }
            Section {
                Text("Click a shortcut, then press the new combination. Delete clears it, Esc cancels. MACE refuses shortcuts macOS or another MACE shortcut already uses, and keeps the old one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
                              detail: "Off by default. When on, MACE briefly copies the selection and restores your clipboard afterwards.",
                              key: .claudeCopyFallback, settings: env.context.settings)
            }
            if !permissions.screenRecording {
                Section {
                    Label("Screenshot context needs Screen Recording permission (General tab).", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let featureView {
                Section("More") { featureView }
            }
        }
        .formStyle(.grouped)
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
                LabeledContent("MACE", value: version)
            }
            Section("Where MACE keeps things") {
                LabeledContent("Settings and history", value: "~/Library/Application Support/MACE/")
                LabeledContent("API key", value: "Login Keychain, service dev.mace.MACE")
                Button("Reveal Data Folder") { Self.revealDataFolder() }
            }
            Section("Complete removal") {
                Text("""
                1. Quit MACE and turn off Open at login (General tab).
                2. Delete MACE.app.
                3. Delete the Keychain item: security delete-generic-password -s dev.mace.MACE
                4. Delete the folder ~/Library/Application Support/MACE
                5. Optional: tccutil reset All dev.mace.MACE to clear the permission entries.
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
