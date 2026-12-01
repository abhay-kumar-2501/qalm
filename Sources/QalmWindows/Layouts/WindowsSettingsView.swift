import QalmCore
import SwiftUI

/// Settings > Windows: the saved layouts (rename, delete) and a note on the keys. Layouts are
/// saved from the command bar ("Save Window Layout…") and applied with "Layout: <name>".
struct WindowsSettingsView: View {
    let store: WindowLayoutStore
    @State private var renaming: String?
    @State private var draft = ""
    @State private var renameFailed = false

    var body: some View {
        Form {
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
                keyNote(["⌃", "⌥", "←"], "Snap left; again for two thirds, then one third")
                keyNote(["⌃", "⌥", "↩"], "Maximize; again to put the window back")
                keyNote(["⌃", "⌥", "⇥"], "Switch windows")
            } header: {
                Text("Keys")
            } footer: {
                Text("Quarters, thirds, moving between displays and Restore have no shortcut yet. Bind them in Shortcuts, or run them from the command bar as “Window: …”.")
            }
        }
        .formStyle(.grouped)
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
        HStack(spacing: 8) {
            if renaming == layout.name {
                TextField("Name", text: $draft)
                    .onSubmit { commitRename(layout.name) }
                    .onExitCommand { renaming = nil }
                if renameFailed {
                    StatusBadge("Name taken", state: .caution)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(layout.name)
                        .lineLimit(1)
                    Text("\(layout.windows.count) \(layout.windows.count == 1 ? "window" : "windows") · "
                         + "\(layout.appCount) \(layout.appCount == 1 ? "app" : "apps")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                    store.delete(layout.name)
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
