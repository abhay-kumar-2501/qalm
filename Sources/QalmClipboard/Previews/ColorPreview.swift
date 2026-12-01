import AppKit
import QalmCore
import SwiftUI

/// A copied colour (design spec 6.2): a 200 pt swatch (on a checkerboard when translucent),
/// one row per `ColorFormat` (click or ⌥⌘1…5 copies it), and WCAG contrast against white and
/// black.
struct ColorPreview: View {
    let color: RGBAColor
    let onCopy: (ColorFormat) -> Void

    static let swatchSize: CGFloat = 200

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 10) {
                swatch
                contrast
            }
            .frame(width: Self.swatchSize)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(ColorFormat.allCases.enumerated()), id: \.element) { index, format in
                    formatRow(format, index: index)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var swatch: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            if color.hasAlpha { Checkerboard(cell: 10) }
            Rectangle().fill(Color(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: color.a))
        }
        .frame(width: Self.swatchSize, height: Self.swatchSize)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
        .accessibilityElement()
        .accessibilityLabel("Colour swatch")
        .accessibilityValue(ColorParsing.hexString(color))
    }

    private var contrast: some View {
        VStack(spacing: 6) {
            contrastRow(on: ColorParsing.white, name: "white", sample: .white)
            contrastRow(on: ColorParsing.black, name: "black", sample: .black)
        }
    }

    private func contrastRow(on background: RGBAColor, name: String, sample: Color) -> some View {
        let ratio = ColorParsing.contrastRatio(color, background)
        let grade = ColorParsing.grade(ratio)
        return HStack(spacing: 8) {
            Text("Aa")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: color.a))
                .frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(sample))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            Text("On \(name)").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(ColorParsing.ratioText(ratio)).monospacedDigit()
            Text(grade.rawValue)
                .font(.caption.weight(.semibold))
                .foregroundStyle(grade == .fail ? Color.red : Color.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Contrast on \(name)")
        .accessibilityValue("\(ColorParsing.ratioText(ratio)), \(grade.rawValue)")
    }

    private func formatRow(_ format: ColorFormat, index: Int) -> some View {
        Button {
            onCopy(format)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(format.title).font(.caption).foregroundStyle(.secondary)
                    Text(format.string(for: color))
                        .font(NativeType.code)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                ShortcutText(["⌥", "⌘", "\(index + 1)"])
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy as \(format.title)")
        .accessibilityValue(format.string(for: color))
    }
}
