import QalmCore
import SwiftUI

/// The control panel (design spec 5.1): Control Centre-shaped modules in one 360-wide column,
/// each a `.nativeCard()`, over the panel's glass; the action bar at the bottom.
struct ControlPanelView: View {
    let model: ControlPanelModel
    /// Content size, so the panel can follow it (top edge fixed).
    var onSize: @MainActor (CGSize) -> Void = { _ in }

    static let width: CGFloat = 360

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Control")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                PanelCloseButton()   // like Esc: fade out, focus back to the user's app
            }
            .padding(.leading, NativeMetrics.padding + 4)
            .padding(.trailing, NativeMetrics.padding)
            .padding(.top, 6)
            VStack(spacing: NativeMetrics.spacing) {
                ForEach(model.parts, id: \.self) { part in
                    switch part {
                    case .audio: SoundModule(model: model)
                    case .keepAwake: KeepAwakeModule(model: model)
                    case .dim: DimmingModule(model: model)
                    case .system: SystemModule(model: model)
                    }
                }
            }
            .padding([.horizontal, .bottom], NativeMetrics.padding)
            // A failure gets the whole bar so its message is readable.
            ActionBar(status: model.status ?? model.focusTitle.map { ActionBarStatus($0) },
                      primary: nil, hints: model.status?.style == .failure ? [] : model.focusHints,
                      showsActions: false)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .nativeAnimation(NativeMotion.settle, value: model.springBack)
        .nativeAnimation(NativeMotion.fade, value: model.status)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
    }
}

/// The keyboard focus ring the panel draws around the focused control (keys reach the panel's
/// `sendEvent`, not SwiftUI focus, so the ring is drawn here in the system focus colour).
struct ControlFocusRing: ViewModifier {
    var isFocused: Bool
    var cornerRadius: CGFloat = 6

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2.5)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func controlFocus(_ focused: Bool, cornerRadius: CGFloat = 6) -> some View {
        modifier(ControlFocusRing(isFocused: focused, cornerRadius: cornerRadius))
    }
}

/// A module's title line.
struct ModuleTitle: View {
    var title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
