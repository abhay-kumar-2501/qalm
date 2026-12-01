import QalmCore
import SwiftUI

/// One slider per display (0…100, step 10; 100 is the 0.15 gamma floor) with a mini screen glyph.
struct DimmingModule: View {
    let model: ControlPanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModuleTitle("Dimming")
            ForEach(model.dimRows) { row in
                HStack(spacing: 8) {
                    MiniScreenView(spec: DimProvider.miniScreen(row.display, level: row.level,
                                                                aspect: model.services.aspect(row.id)),
                                   showsWallpaper: false)
                        .frame(width: 28, height: 18)
                        .accessibilityHidden(true)
                    Text(row.display.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 104, alignment: .leading)
                    Slider(value: Binding(get: { Double(row.level) },
                                          set: { model.setDim(SoundModule.snap($0, Double(DimmingFeature.step)), on: row.display) }),
                           in: 0...100)
                        .controlSize(.small)
                        .controlFocus(model.focus == .dim(row.id))
                        .accessibilityLabel("Dim \(row.display.name)")
                        .accessibilityValue(DimProvider.levelLabel(Double(row.level)))
                    Text(DimProvider.levelLabel(Double(row.level)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
            Text(DimProvider.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .nativeCard()
    }
}
