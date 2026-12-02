import AppKit
import QalmCore
import SwiftUI

/// A copied image (design spec 6.2): aspect-fit on a checkerboard, the 960 px thumbnail
/// decoded off the main actor (`ClipboardDetailLoader`); ⌘Y zooms it to fill the panel.
struct ImagePreview: View {
    let image: CGImage?
    let pixelWidth: Int?
    let pixelHeight: Int?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Checkerboard().opacity(0.6)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            HStack {
                if let pixelWidth, let pixelHeight {
                    Text("\(pixelWidth) × \(pixelHeight)").monospacedDigit()
                }
                Spacer()
                Text("Zoom")
                ShortcutText(["⌘", "Y"])
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Image")
        .accessibilityValue(pixelWidth.map { "\($0) by \(pixelHeight ?? 0) pixels" } ?? "")
    }
}
