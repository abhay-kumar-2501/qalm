import AppKit
import QalmCore
import ServiceManagement
import SwiftUI

/// One setting's current value, kept up to date while the view shows it: a change made anywhere
/// else (the menu bar, the command bar, "Reset All Settings") shows at once.
@MainActor @Observable final class ObservedSetting<Value: Codable & Sendable & Equatable> {
    private(set) var value: Value
    @ObservationIgnored private var token: ObservationToken?

    init(_ key: SettingKey<Value>, settings: any SettingsStoring) {
        value = settings.get(key)
        token = settings.observe(key) { [weak self] in self?.update($0) }
    }

    func update(_ newValue: Value) {
        if value != newValue { value = newValue }
    }
}

/// A toggle bound to a Bool setting.
struct SettingToggle: View {
    let title: String
    var detail: String?
    let key: SettingKey<Bool>
    let settings: any SettingsStoring
    var onChange: ((Bool) -> Void)?
    @State private var setting: ObservedSetting<Bool>

    init(title: String, detail: String? = nil, key: SettingKey<Bool>, settings: any SettingsStoring,
         onChange: ((Bool) -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.key = key
        self.settings = settings
        self.onChange = onChange
        _setting = State(initialValue: ObservedSetting(key, settings: settings))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { setting.value }, set: { newValue in
                setting.update(newValue)
                settings.set(key, newValue)
                onChange?(newValue)
            }))
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Status dot, name, what it is for, and one button that asks for the permission.
struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    var optional = false
    /// Screen Recording only: macOS applies a new grant after qalm restarts.
    var needsRelaunch = false
    let grant: () -> Void
    var relaunch: (() -> Void)?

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
                if needsRelaunch && !granted {
                    Text("If you just allowed qalm, macOS applies it after qalm restarts.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if granted {
                Text("Granted").foregroundStyle(.secondary)
            } else {
                if needsRelaunch, let relaunch {
                    Button("Quit & Reopen qalm", action: relaunch)
                }
                Button("Grant…", action: grant)
            }
        }
    }
}

/// API key entry. A typed key is saved when the user leaves the field (Save, Return, switching
/// pane, Continue in onboarding); the field never shows a saved key again.
struct APIKeyField: View {
    @Bindable var model: APIKeyDraftModel
    /// Settings stops a running check when the pane goes away; onboarding lets it finish.
    var cancelCheckOnDisappear = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField(model.saved ? "Enter a new key to replace the saved one" : "Anthropic API key (sk-ant-…)",
                            text: $model.draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.commit() }
                Button("Save") { model.commit() }
                    .disabled(!model.hasUnsavedDraft)
                if model.saved {
                    Button("Remove", role: .destructive) { model.remove() }
                }
            }
            statusLine
            Link("Get a key", destination: APIKeyChecker.keysPage)
                .font(.caption)
        }
        .onAppear { model.refresh() }
        .onDisappear {
            // Leaving the pane with a typed key saves it instead of dropping it.
            model.commit()
            if cancelCheckOnDisappear { model.cancelChecks() }
        }
        .onChange(of: model.status) { _, status in
            // VoiceOver says the result; the label alone would not be announced.
            if case .checked(let result) = status {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: result.message])
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        if model.hasUnsavedDraft {
            Label("Not saved yet. Press Save or Return.", systemImage: "exclamationmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            switch model.status {
            case .failure(let text):
                Label(text, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
            case .checking:
                Label("Checking the key…", systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
            case .checked(let result):
                Label {
                    Text(result == .works ? "Key saved. Key works." : result.message).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: result == .works ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result == .works ? Color.green : Color.orange)
                }
                .font(.caption)
            case .idle:
                if model.saved {
                    Label {
                        Text("Key saved").foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                    }
                    .font(.caption)
                } else {
                    Text("Stored in your Mac's Keychain only. Never written to settings or logs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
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
                    Label {
                        Text("Waiting for approval in System Settings > General > Login Items.")
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                    }
                    .font(.caption)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            if let error = model.error {
                Label(error, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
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
                               title: row.descriptor.title,
                               onCapture: { model.attempt(row.id, $0) },
                               onClear: { model.clear(row.id) },
                               onRecordingChange: { model.recordingChanged($0) })
                    .frame(width: 160, height: 24)
                Button {
                    editingPassthrough = true
                } label: {
                    Image(systemName: passthrough.isEmpty ? "arrow.uturn.forward.square" : "arrow.uturn.forward.square.fill")
                }
                .help("Let these apps keep this shortcut")
                .accessibilityLabel("Let these apps keep this shortcut")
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
                Label {
                    Text("Not changed. \(rejection)").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                }
                .font(.caption)
            } else if let note = Self.note(for: row.state, titleOf: model.title(of:),
                                           releasedIn: Self.releasingApp(passthrough)) {
                Label {
                    Text(note.text).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: note.symbol).foregroundStyle(note.isProblem ? Color.orange : Color.secondary)
                }
                .font(.caption)
            }
            if !passthrough.isEmpty {
                Text("These apps keep this shortcut: " + passthrough.map(AppNames.name(for:)).joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The app in front, when it is one this shortcut is given to (`hotkeys.passthrough`).
    static func releasingApp(_ passthrough: [String],
                             frontmost: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier) -> String? {
        guard let frontmost, passthrough.contains(frontmost) else { return nil }
        return frontmost
    }

    /// `releasedIn`: the bundle ID of the app in front when this shortcut is paused because the
    /// user gave it to that app; nil when it is paused for an app on the exclusion list.
    static func note(for state: HotkeyState,
                     titleOf: (HotkeyID) -> String? = { _ in nil },
                     releasedIn: String? = nil) -> (text: String, symbol: String, isProblem: Bool)? {
        switch state {
        case .active: nil
        case .unbound: ("No shortcut set.", "minus.circle", false)
        case .featureDisabled: ("Feature is switched off.", "pause.circle", false)
        case .suspended:
            if let releasedIn {
                ("Paused while \(AppNames.name(for: releasedIn)) is in front. That app keeps this shortcut.", "pause.circle", false)
            } else {
                ("Paused while an excluded app is in front.", "pause.circle", false)
            }
        case .conflict(_, let conflict): (conflict.explanation(titleOf: titleOf) + ". The shortcut is not registered.", "exclamationmark.triangle.fill", true)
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

/// The "Let these apps keep this shortcut" popover of one Shortcuts row (spec 2.4): the apps in which this one
/// hotkey is released, edited in `hotkeys.passthrough`. `HotkeyCenter` applies a change at once.
struct PassthroughEditor: View {
    let hotkeyID: HotkeyID
    let title: String
    @Binding var bundleIDs: [String]
    let settings: any SettingsStoring

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Let these apps keep “\(title)”").font(.headline)
            Text("While one of these apps is in front, this shortcut goes to that app instead of qalm. Your other shortcuts keep working there.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if bundleIDs.isEmpty {
                Text("No apps.").foregroundStyle(.secondary)
            }
            AppIDList(bundleIDs: bundleIDs, remove: { id in update(bundleIDs.filter { $0 != id }) })
            Button("Add App…") { update(AppNames.pick(adding: bundleIDs, prompt: "Add")) }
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
                Spacer()
                Button {
                    remove(id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(AppNames.name(for: id))")
            }
        }
    }
}
