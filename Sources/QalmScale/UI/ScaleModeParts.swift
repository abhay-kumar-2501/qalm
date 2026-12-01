import QalmCore
import SwiftUI

// Pieces shared by the modes that replace the right column (design spec 1.4, 212 × 195).

enum ScaleModeMetrics {
    static let size = CGSize(width: 212, height: 195)
}

/// A mode's title row with a close button (Esc does the same).
struct ScaleModeHeader: View {
    var title: String
    var trailing: String?
    var close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if let trailing {
                Text(trailing).font(.subheadline.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Close (Esc)")
            .accessibilityLabel("Close")
        }
        .frame(height: 18)
    }
}

/// Reference masses as a menu, plus a grams field for Custom.
struct ScaleMassPicker: View {
    @Binding var selected: ReferenceMass
    @Binding var custom: String

    var body: some View {
        HStack(spacing: 6) {
            Picker("Mass", selection: $selected) {
                ForEach(ReferenceMass.all) { mass in
                    Text(mass.grams.map { String(format: "%@ · %.3g g", mass.name, $0) } ?? mass.name).tag(mass)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            if selected.grams == nil {
                TextField("grams", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 56)
            }
        }
    }
}

/// The mode container: the right column's frame and card.
struct ScaleModeCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: ScaleModeMetrics.size.width, height: ScaleModeMetrics.size.height, alignment: .topLeading)
            .scaleCard(padding: 0)
    }
}
