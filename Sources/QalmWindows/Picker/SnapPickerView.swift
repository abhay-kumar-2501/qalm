import QalmCore
import SwiftUI

/// The snap picker's content, 600 × 364 (design spec 4.3): title row, live mini screen beside the
/// 5 × 3 placement tiles, saved layouts as chips, and the action bar.
struct SnapPickerView: View {
    static let size = CGSize(width: 600, height: 364)
    static let titleHeight: CGFloat = 44
    static let layoutsHeight: CGFloat = 36
    static let miniScreen = CGSize(width: 320, height: 200)

    let state: SnapPickerState
    var onTile: (PlacementTileKind) -> Void = { _ in }
    var onHoverTile: (PlacementTileKind?) -> Void = { _ in }
    var onLayout: (String) -> Void = { _ in }
    var onHoverLayout: (String?) -> Void = { _ in }
    var onDisplay: (Int) -> Void = { _ in }
    var onSave: () -> Void = {}
    /// Draws the display menu as a label (offscreen renders).
    var staticLayout = false

    var body: some View {
        VStack(spacing: 0) {
            titleRow
            HStack(alignment: .center, spacing: 18) {
                MiniScreenView(spec: state.shownSpec)
                    .frame(width: Self.miniScreen.width, height: Self.miniScreen.height)
                    .nativeAnimation(NativeMotion.select, value: state.shownSpec)
                tiles
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            layoutsRow
            ActionBar(status: state.status.isEmpty ? nil : ActionBarStatus(state.status), primary: "Keep",
                      hints: [KeyHint(keys: ["esc"], action: "Revert")])
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .bottomTrailing) {
            if state.actions.isOpen {
                ActionPanelView(model: state.actions)
                    .padding(.trailing, 10)
                    .padding(.bottom, NativeKitMetrics.actionBarHeight + 6)
                    .transition(.opacity)
            }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            if let path = state.bundlePath {
                Image(nsImage: IconCache.shared.icon(forFile: URL(fileURLWithPath: path)))
                    .resizable()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "macwindow").foregroundStyle(.secondary).frame(width: 20, height: 20)
            }
            Text(state.title)
                .font(.headline)
                .foregroundStyle(state.isFullScreen ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            displayControl
            PanelCloseButton()
                .padding(.trailing, -8)
        }
        .padding(.horizontal, 16)
        .frame(height: Self.titleHeight)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var displayControl: some View {
        let names = state.displayNames
        let current = names.indices.contains(state.displayIndex) ? names[state.displayIndex] : ""
        if names.count > 1 && staticLayout {
            // Offscreen renders cannot draw an AppKit menu button.
            HStack(spacing: 4) {
                Text(current)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .foregroundStyle(.secondary)
        } else if names.count > 1 {
            Menu {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    Button(name) { onDisplay(index) }
                        .disabled(index == state.displayIndex)
                }
            } label: {
                Text(current)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(state.isFullScreen)
            .accessibilityLabel("Display")
            .accessibilityValue(current)
        } else if !current.isEmpty {
            Text(current).foregroundStyle(.secondary)
        }
    }

    private var tiles: some View {
        VStack(spacing: 6) {
            ForEach(Array(PlacementTiles.grid.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { kind in
                        PlacementTile(kind: kind, enabled: !state.isFullScreen, highlighted: state.hoveredTile == kind,
                                      onHover: { inside in
                                          if inside {
                                              onHoverTile(kind)
                                          } else if state.hoveredTile == kind {
                                              onHoverTile(nil)
                                          }
                                      },
                                      onPick: { onTile(kind) })
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Placements")
    }

    @ViewBuilder
    private var layoutsRow: some View {
        HStack(spacing: 6) {
            if state.isSaving {
                Text("Name")
                    .foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    Text(state.saveName)
                    Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 15)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .frame(minWidth: 180, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.accentColor.opacity(0.6)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Layout name")
                .accessibilityValue(state.saveName)
                Spacer(minLength: 8)
                HStack(spacing: 5) { Text("Save").foregroundStyle(.secondary); ShortcutText("↩") }
                HStack(spacing: 5) { Text("Cancel").foregroundStyle(.secondary); ShortcutText("esc") }
            } else {
                Text("Layouts")
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                if state.layouts.isEmpty {
                    Text("None saved yet")
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(state.layouts.enumerated()), id: \.offset) { index, name in
                    chip(key: "\(index + 1)", title: name) { onLayout(name) }
                        .onHover { inside in onHoverLayout(inside ? name : nil) }
                }
                Spacer(minLength: 8)
                chip(key: "S", title: "Save…", action: onSave)
                    .disabled(state.isFullScreen)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: Self.layoutsHeight)
    }

    private func chip(key: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(key).foregroundStyle(.tertiary).monospacedDigit()
                Text(title).foregroundStyle(.primary)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue("Key \(key)")
    }
}
