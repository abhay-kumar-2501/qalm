import AppKit
import QalmCore
import ServiceManagement
import SwiftUI

/// A toggle bound to a Bool setting.
struct SettingToggle: View {
    let title: String
    var detail: String?
    let key: SettingKey<Bool>
    let settings: any SettingsStoring
    var onChange: ((Bool) -> Void)?
    @State private var value: Bool

    init(title: String, detail: String? = nil, key: SettingKey<Bool>, settings: any SettingsStoring,
         onChange: ((Bool) -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.key = key
        self.settings = settings
        self.onChange = onChange
        _value = State(initialValue: settings.get(key))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { value }, set: { newValue in
                value = newValue
                settings.set(key, newValue)
                onChange?(newValue)
            }))
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Status dot, name, what it is for, and the grant buttons.
struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    var optional = false
    let grant: () -> Void
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(granted ? Color.green : (optional ? Color.orange : Color.red))
                .frame(width: 10, height: 10)
                .padding(.top, 5)
                .accessibilityLabel(granted ? "Granted" : "Not granted")
            VStack(alignment: .leading, spacing: 2) {
                Text(title + (optional ? " (optional)" : "")).font(.body)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("Granted").foregroundStyle(.secondary)
            } else {
                Button("Grant…", action: grant)
                Button("Open Settings", action: openSettings)
            }
        }
    }
}

/// API key entry. The key goes straight to the Keychain; the field never shows it again.
struct APIKeyField: View {
    let secrets: any SecretStoring
    @State private var draft = ""
    @State private var saved = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField(saved ? "Enter a new key to replace the saved one" : "Anthropic API key (sk-ant-…)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if saved {
                    Button("Remove", role: .destructive, action: remove)
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.red)
            } else if saved {
                Label("Key saved", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            } else {
                Text("Stored in your login Keychain only. Never written to settings or logs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        saved = secrets.exists(account: KeychainStore.anthropicAPIKeyAccount)
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try secrets.write(key, account: KeychainStore.anthropicAPIKeyAccount)
            draft = ""
            message = nil
            saved = true
        } catch {
            message = "Could not save the key: \(error)"
        }
    }

    private func remove() {
        do {
            try secrets.delete(account: KeychainStore.anthropicAPIKeyAccount)
            saved = false
            message = nil
        } catch {
            message = "Could not remove the key: \(error)"
        }
    }
}

struct LoginItemToggle: View {
    @Bindable var model: LoginItemModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open qalm at login", isOn: Binding(get: { model.isOn }, set: { model.setEnabled($0) }))
            if model.status == .requiresApproval {
                HStack {
                    Text("Waiting for approval in System Settings > General > Login Items.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { model.refresh() }
    }
}

/// One hotkey: title, recorder, reset, and any conflict or refusal reason.
struct ShortcutRow: View {
    let row: ShortcutsModel.Row
    @Bindable var model: ShortcutsModel
    let settings: any SettingsStoring
    @State private var passthrough: [String]
    @State private var editingPassthrough = false

    init(row: ShortcutsModel.Row, model: ShortcutsModel, settings: any SettingsStoring) {
        self.row = row
        self.model = model
        self.settings = settings
        _passthrough = State(initialValue: settings.get(.hotkeyPassthrough)[row.id.rawValue] ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(row.descriptor.title)
                Spacer()
                HotkeyRecorder(combo: row.state.combo,
                               onCapture: { model.attempt(row.id, $0) },
                               onClear: { model.clear(row.id) })
                    .frame(width: 160, height: 24)
                Button {
                    editingPassthrough = true
                } label: {
                    Image(systemName: passthrough.isEmpty ? "arrow.uturn.forward.square" : "arrow.uturn.forward.square.fill")
                }
                .help("Pass through in…")
                .accessibilityLabel("Pass through in…")
                .popover(isPresented: $editingPassthrough, arrowEdge: .trailing) {
                    PassthroughEditor(hotkeyID: row.id, title: row.descriptor.title, bundleIDs: $passthrough, settings: settings)
                }
                Button {
                    model.reset(row.id)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .help("Reset to default (\(row.descriptor.defaultCombo?.displayString ?? "none"))")
                .accessibilityLabel("Reset to default")
            }
            if let rejection = model.rejections[row.id] {
                Label("Not changed. \(rejection)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(HUDColor.caution)
            } else if let note = Self.note(for: row.state) {
                Label(note.text, systemImage: note.symbol)
                    .font(.caption).foregroundStyle(note.isProblem ? HUDColor.caution : Color.secondary)
            }
            if !passthrough.isEmpty {
                Text("Passed through in " + passthrough.map(AppNames.name(for:)).joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func note(for state: HotkeyState) -> (text: String, symbol: String, isProblem: Bool)? {
        switch state {
        case .active: nil
        case .unbound: ("No shortcut set.", "minus.circle", false)
        case .featureDisabled: ("Feature is switched off.", "pause.circle", false)
        case .suspended: ("Paused while an excluded app is in front.", "pause.circle", false)
        case .conflict(_, let conflict): (conflict.message + ". The shortcut is not registered.", "exclamationmark.triangle.fill", true)
        }
    }
}

/// Apps in which every qalm hotkey is released.
struct ExclusionList: View {
    let settings: any SettingsStoring
    @State private var bundleIDs: [String]

    init(settings: any SettingsStoring) {
        self.settings = settings
        _bundleIDs = State(initialValue: settings.get(.hotkeyExcludedBundleIDs))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("While one of these apps is in front, qalm releases all its shortcuts so the app keeps them. Useful for Emacs-style terminals and editors.")
                .font(.caption).foregroundStyle(.secondary)
            if bundleIDs.isEmpty {
                Text("No excluded apps.").foregroundStyle(.secondary)
            }
            AppIDList(bundleIDs: bundleIDs, remove: { id in update(bundleIDs.filter { $0 != id }) })
            Button("Add App…") { update(AppNames.pick(adding: bundleIDs, prompt: "Exclude")) }
        }
    }

    private func update(_ ids: [String]) {
        bundleIDs = ids
        settings.set(.hotkeyExcludedBundleIDs, ids)
    }
}

/// The "Pass through in…" popover of one Shortcuts row (spec 2.4): the apps in which this one
/// hotkey is released, edited in `hotkeys.passthrough`. `HotkeyCenter` applies a change at once.
struct PassthroughEditor: View {
    let hotkeyID: HotkeyID
    let title: String
    @Binding var bundleIDs: [String]
    let settings: any SettingsStoring

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pass through “\(title)” in…").font(.headline)
            Text("While one of these apps is in front, this shortcut goes to the app instead of qalm. Your other shortcuts keep working there.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if bundleIDs.isEmpty {
                Text("No apps.").foregroundStyle(.secondary)
            }
            AppIDList(bundleIDs: bundleIDs, remove: { id in update(bundleIDs.filter { $0 != id }) })
            Button("Add App…") { update(AppNames.pick(adding: bundleIDs, prompt: "Pass Through")) }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func update(_ ids: [String]) {
        bundleIDs = ids
        var map = settings.get(.hotkeyPassthrough)
        map[hotkeyID.rawValue] = ids.isEmpty ? nil : ids
        settings.set(.hotkeyPassthrough, map)
    }
}

/// Apps by bundle ID, each with a remove button.
struct AppIDList: View {
    let bundleIDs: [String]
    let remove: (String) -> Void

    var body: some View {
        ForEach(bundleIDs, id: \.self) { id in
            HStack {
                Text(AppNames.name(for: id))
                Text(id).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    remove(id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(id)")
            }
        }
    }
}

@MainActor enum AppNames {
    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Asks for apps in /Applications; returns `ids` with the chosen bundle IDs appended.
    static func pick(adding ids: [String], prompt: String) -> [String] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return ids }
        var result = ids
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !result.contains(id) { result.append(id) }
        }
        return result
    }
}
