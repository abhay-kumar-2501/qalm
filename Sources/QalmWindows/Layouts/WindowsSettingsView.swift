import QalmCore
import SwiftUI

/// Settings > Windows: the saved layouts (rename, delete) and a note on the keys. Layouts are
/// saved from the command bar ("Save Window Layout…") and applied with "Layout: <name>".
struct WindowsSettingsView: View {
    let store: WindowLayoutStore
    @Environment(\.hudRendering) private var rendering
    @State private var renaming: String?
    @State private var draft = ""
    @State private var renameFailed = false

    var body: some View {
        let a11y = rendering.accessibility
        VStack(alignment: .leading, spacing: HUDMetrics.cardPadding) {
            sectionLabel("Saved layouts")
            let layouts = store.layouts
            if layouts.isEmpty {
                Text("No layouts yet. Arrange your windows, then run “Save Window Layout…” from the command bar.")
                    .font(HUDFont.body)
                    .foregroundStyle(HUDColor.secondaryText(a11y))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(layouts, id: \.name) { layout in
                        row(layout)
                        if layout.name != layouts.last?.name {
                            Rectangle().fill(HUDColor.divider(a11y)).frame(height: HUDMetrics.hairline)
                        }
                    }
                }
                .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
            }

            sectionLabel("Keys")
            VStack(alignment: .leading, spacing: HUDMetrics.grid) {
                keyNote(["⌃", "⌥", "←"], "Snap left; again for two thirds, then one third")
                keyNote(["⌃", "⌥", "↩"], "Maximize; again to put the window back")
                keyNote(["⌃", "⌥", "⇥"], "Switch windows")
                Text("Quarters, thirds, moving between displays and Restore have no shortcut yet. Bind them in Shortcuts, or run them from the command bar as “Window: …”.")
                    .font(HUDFont.micro)
                    .foregroundStyle(HUDColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(HUDMetrics.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HUDColor.panel)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(HUDFormat.label(text))
            .font(HUDFont.label)
            .tracking(HUDFont.labelTracking)
            .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            .accessibilityAddTraits(.isHeader)
    }

    private func keyNote(_ keys: [String], _ text: String) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in HUDKeycap(key, compact: true) }
            Text(text)
                .font(HUDFont.body)
                .foregroundStyle(HUDColor.textPrimary)
                .padding(.leading, HUDMetrics.grid)
        }
    }

    @ViewBuilder
    private func row(_ layout: WindowLayout) -> some View {
        let a11y = rendering.accessibility
        HStack(spacing: HUDMetrics.grid) {
            if renaming == layout.name {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(HUDFont.body)
                    .foregroundStyle(HUDColor.textPrimary)
                    .onSubmit { commitRename(layout.name) }
                    .onExitCommand { renaming = nil }
                if renameFailed {
                    HUDChip("Name taken", tint: .caution, glyph: MetricState.caution.glyph)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(layout.name)
                        .font(HUDFont.body)
                        .foregroundStyle(HUDColor.textPrimary)
                        .lineLimit(1)
                    Text("\(layout.windows.count) \(layout.windows.count == 1 ? "window" : "windows") · "
                         + "\(layout.appCount) \(layout.appCount == 1 ? "app" : "apps")")
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.textTertiary)
                }
            }
            Spacer(minLength: HUDMetrics.grid)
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
        .foregroundStyle(HUDColor.secondaryText(a11y))
        .padding(.horizontal, HUDMetrics.cardPadding)
        .padding(.vertical, HUDMetrics.grid)
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: HUDMetrics.grid * 3, height: HUDMetrics.grid * 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
