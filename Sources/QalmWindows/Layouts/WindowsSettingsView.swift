import QalmCore
import SwiftUI

/// Settings > Windows: the snap ghost and switcher options, the saved layouts (each with a mini
/// screen; rename, delete) and a note on the keys. Layouts are saved from the command bar ("Save
/// Window Layout…") and applied with "Layout: <name>".
struct WindowsSettingsView: View {
    static let layoutPreviewSize = CGSize(width: 96, height: 60)

    let store: WindowLayoutStore
    let settings: any SettingsStoring
    /// Screen Recording status and the explicit request (only ever called from the button below).
    var permissions: (any PermissionChecking)?
    /// The shortcut registry, so the Keys list shows what is really bound.
    var hotkeys: (any HotkeyRegistering)?
    /// The first display of a layout as a mini screen.
    var preview: @MainActor (WindowLayout) -> MiniScreenSpec? = { _ in nil }

    @State private var renaming: String?
    @State private var deleting: String?
    @State private var shortcutWatch: ObservationToken?
    @State private var shortcuts = WindowsSettings.ShortcutList(rows: [], unboundCount: 0)
    @State private var draft = ""
    @State private var renameFailed = false
    @State private var snapGhost = SettingKey<Bool>.windowsSnapGhost.defaultValue
    @State private var thumbnails = SettingKey<Bool>.windowsThumbnails.defaultValue
    @State private var screenRecordingGranted = true
    @State private var style = SettingKey<SwitcherStyle>.windowsSwitcherStyle.defaultValue

    var body: some View {
        Form {
            Section("Snapping") {
                Toggle("Show where the window lands", isOn: $snapGhost)
                    .onChange(of: snapGhost) { _, value in settings.set(.windowsSnapGhost, value) }
            }

            Section {
                Toggle(isOn: $thumbnails) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live window previews in the switcher")
                        Text(WindowsSettings.thumbnailsCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onChange(of: thumbnails) { _, value in settings.set(.windowsThumbnails, value) }
                if thumbnails, !screenRecordingGranted {
                    LabeledContent {
                        Button("Grant Screen Recording") {
                            permissions?.request(.screenRecording)
                            refreshPermission()
                        }
                    } label: {
                        Text("Needs Screen Recording")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("Switcher", selection: $style) {
                    Text("List").tag(SwitcherStyle.list)
                    Text("Grid").tag(SwitcherStyle.grid)
                }
                .disabled(!thumbnails)
                .onChange(of: style) { _, value in settings.set(.windowsSwitcherStyle, value) }
            } header: {
                Text("Switcher")
            } footer: {
                Text("Grid needs live previews. ⌘G switches between list and grid while the switcher is open.")
            }

            Section("Saved layouts") {
                let layouts = store.layouts
                if layouts.isEmpty {
                    Text("No layouts yet. Arrange your windows, then run “Save Window Layout…” from the command bar.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(layouts, id: \.name) { layout in
                        row(layout)
                    }
                }
            }

            Section {
                ForEach(shortcuts.rows, id: \.title) { row in
                    keyNote([row.keys], row.title)
                }
            } header: {
                Text("Keys")
            } footer: {
                if shortcuts.unboundCount > 0 {
                    Text("Other window actions have no working shortcut. Set one in Shortcuts, or run them from the command bar as “Window: …”.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            snapGhost = settings.get(.windowsSnapGhost)
            thumbnails = settings.get(.windowsThumbnails)
            style = settings.get(.windowsSwitcherStyle)
            refreshPermission()
            refreshShortcuts()
            shortcutWatch = hotkeys?.observeStates { _, _ in refreshShortcuts() }
        }
        .onDisappear { shortcutWatch = nil }
        .confirmationDialog("Delete this layout?", isPresented: Binding(get: { deleting != nil },
                                                                         set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { name in
            Button("Delete “\(name)”", role: .destructive) { store.delete(name) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This can’t be undone.")
        }
    }

    private func refreshShortcuts() {
        shortcuts = WindowsSettings.shortcutList(hotkeys?.all ?? [])
    }

    private func refreshPermission() {
        screenRecordingGranted = permissions.map { $0.status(.screenRecording) == .granted } ?? true
    }

    private func keyNote(_ keys: [String], _ text: String) -> some View {
        LabeledContent {
            ShortcutText(keys)
        } label: {
            Text(text)
        }
    }

    @ViewBuilder
    private func row(_ layout: WindowLayout) -> some View {
        HStack(spacing: 10) {
            if renaming == layout.name {
                LayoutMiniScreen(spec: preview(layout))
                TextField("Name", text: $draft)
                    .onSubmit { commitRename(layout.name) }
                    .onExitCommand { renaming = nil }
                if renameFailed {
                    StatusBadge("Name taken", state: .caution)
                }
            } else {
                LayoutSummary(layout: layout, spec: preview(layout))
            }
            Spacer(minLength: 8)
            if renaming == layout.name {
                iconButton("checkmark", "Save name") { commitRename(layout.name) }
            } else {
                iconButton("pencil", "Rename \(layout.name)") {
                    draft = layout.name
                    renameFailed = false
                    renaming = layout.name
                }
                iconButton("trash", "Delete \(layout.name)") {
                    if renaming == layout.name { renaming = nil }
                    deleting = layout.name
                }
            }
        }
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
    }

    private func commitRename(_ name: String) {
        if store.rename(name, to: draft) {
            renaming = nil
            renameFailed = false
        } else if draft.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame {
            renaming = nil                      // unchanged
        } else {
            renameFailed = true
        }
    }
}

/// The 96 × 60 mini screen of a saved layout (its first display, apps not running dimmed).
struct LayoutMiniScreen: View {
    let spec: MiniScreenSpec?

    var body: some View {
        MiniScreenView(spec: spec ?? .placeholder, showsWallpaper: false)
            .frame(width: WindowsSettingsView.layoutPreviewSize.width, height: WindowsSettingsView.layoutPreviewSize.height)
    }
}

/// A saved layout's mini screen, name and counts (Settings > Windows).
struct LayoutSummary: View {
    let layout: WindowLayout
    let spec: MiniScreenSpec?

    var body: some View {
        HStack(spacing: 10) {
            LayoutMiniScreen(spec: spec)
            VStack(alignment: .leading, spacing: 2) {
                Text(layout.name)
                    .lineLimit(1)
                Text("\(layout.windows.count) \(layout.windows.count == 1 ? "window" : "windows") · "
                     + "\(layout.appCount) \(layout.appCount == 1 ? "app" : "apps")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
