import AppKit
import SwiftUI

/// The field zone (design spec 3.3): mode glyph, the AppKit search field with the inline
/// completion ghost after the caret, then the target-app chip and the mode chip.
struct CommandBarFieldView: View {
    let model: CommandBarModel
    /// The real field; nil in offscreen renders, where the query is drawn as text.
    var field: NSTextField?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let glyph = CommandBarRules.modeGlyph(query: model.query, top: model.rows.first)
        HStack(spacing: CommandBarLayout.glyphGap) {
            ZStack {
                Image(systemName: glyph)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(.secondary)
                    .id(glyph)
                    .transition(.opacity)
            }
            .frame(width: CommandBarLayout.glyphBox, height: CommandBarLayout.glyphBox)
            .animation(NativeMotion.resolved(NativeMotion.fade, reduceMotion: reduceMotion), value: glyph)
            .accessibilityHidden(true)

            ZStack(alignment: .leading) {
                if let field {
                    CommandBarFieldHost(field: field)
                } else {
                    Text(model.query.isEmpty ? CommandBarRules.placeholder : model.query)
                        .font(NativeType.field)
                        .foregroundStyle(model.query.isEmpty ? .tertiary : .primary)
                        .lineLimit(1)
                        .padding(.leading, 2)
                }
                if let ghost = CommandBarRules.completionGhost(query: model.query, completion: model.selectedItem?.completion) {
                    Text(ghost)
                        .font(NativeType.field)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .offset(x: 2 + CommandBarRules.fieldTextWidth(model.query))
                        .allowsHitTesting(false)
                        .accessibilityLabel("Tab completes " + model.query + ghost)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)

            if let item = model.selectedItem, CommandBarRules.actsOnTargetApp(item), let name = model.targetAppName {
                HStack(spacing: 5) {
                    if let icon = model.targetAppIcon {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                    }
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .fixedSize()
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Acts on " + name)
            }
            if let chip = CommandBarRules.modeChip(query: model.query) {
                TagLabel(chip).fixedSize()
            }
            PanelCloseButton()   // like Esc: fade out, focus back to the user's app
                .padding(.trailing, -8)
        }
        .padding(.leading, CommandBarLayout.fieldLeadingInset)
        .padding(.trailing, CommandBarLayout.fieldTrailingInset)
        .frame(height: CommandBarLayout.fieldHeight)
    }
}

/// Hosts the controller's `NSTextField` (its delegate wiring is unchanged).
struct CommandBarFieldHost: NSViewRepresentable {
    let field: NSTextField

    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ nsView: NSTextField, context: Context) {}
}
