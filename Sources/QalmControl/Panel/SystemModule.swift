import QalmCore
import SwiftUI

/// Dark mode, Lock, Sleep, Empty Trash…: 76 × 52 buttons, symbol over label.
struct SystemModule: View {
    let model: ControlPanelModel

    static let buttonSize = CGSize(width: 76, height: 52)

    static func label(_ action: SystemAction) -> String {
        switch action {
        case .toggleDarkMode: "Dark mode"
        case .lock: "Lock"
        case .sleep: "Sleep"
        case .emptyTrash: "Empty Trash…"
        }
    }

    var body: some View {
        // Four 76-wide buttons fill the 336 pt card with a tighter inset than the other modules.
        HStack(spacing: 5) {
            ForEach(ControlPanelModel.systemOrder, id: \.self) { action in
                button(action)
            }
        }
        .frame(maxWidth: .infinity)
        .nativeCard(padding: 8)
    }

    private func button(_ action: SystemAction) -> some View {
        let active = action == .toggleDarkMode && model.isDark
        return Button {
            Task { await model.perform(action) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: action.symbol)
                    .font(.title3)
                    .foregroundStyle(active ? Color.accentColor : .primary)
                Text(Self.label(action))
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
            .background(active ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.7)),
                        in: RoundedRectangle(cornerRadius: NativeKitMetrics.tileCornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlFocus(model.focus == .system(action), cornerRadius: NativeKitMetrics.tileCornerRadius)
        .accessibilityLabel(Self.label(action))
        .accessibilityValue(action == .toggleDarkMode ? (model.isDark ? "On" : "Off") : "")
    }
}
