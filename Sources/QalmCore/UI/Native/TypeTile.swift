import AppKit
import SwiftUI

/// What a 32 × 32 leading tile shows (design spec 2.5).
public enum TypeTileKind: Sendable, Equatable {
    /// A decoded thumbnail.
    case image(CGImage)
    /// A colour swatch; `"#RRGGBB"` or `"#RRGGBBAA"`.
    case color(hex: String)
    /// First letter of a site on a tint derived from `seed` (the host), stable per site.
    case monogram(String, seed: String)
    /// The Finder icon of a file, with an optional count badge.
    case fileIcon(URL, count: Int)
    /// An SF Symbol in secondary on a quaternary well (`curlybraces`, `textformat`, `number`).
    case symbol(String)

    public static func == (lhs: TypeTileKind, rhs: TypeTileKind) -> Bool {
        switch (lhs, rhs) {
        case (.image(let a), .image(let b)): a === b
        case (.color(let a), .color(let b)): a == b
        case (.monogram(let a, let s), .monogram(let b, let t)): a == b && s == t
        case (.fileIcon(let a, let n), .fileIcon(let b, let m)): a == b && n == m
        case (.symbol(let a), .symbol(let b)): a == b
        default: false
        }
    }
}

/// The leading tile of Clipboard and command rows.
public struct TypeTile: View {
    public var kind: TypeTileKind
    public var size: CGFloat

    public init(_ kind: TypeTileKind, size: CGFloat = 32) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: NativeKitMetrics.tileCornerRadius, style: .continuous)
        Group {
            switch kind {
            case .image(let image):
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(shape)
            case .color(let hex):
                shape.fill(TypeTile.color(hex: hex) ?? .clear)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            case .monogram(let letter, let seed):
                shape.fill(TypeTile.monogramTint(seed: seed).opacity(0.85))
                    .overlay(Text(letter.prefix(1).uppercased())
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(.white))
            case .fileIcon(let url, let count):
                Image(nsImage: IconCache.shared.icon(forFile: url))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        if count > 1 {
                            Text("\(count)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .background(Color.accentColor, in: Capsule())
                        }
                    }
            case .symbol(let name):
                shape.fill(.quaternary.opacity(0.6))
                    .overlay(Image(systemName: name)
                        .font(.system(size: size * 0.45))
                        .foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// A stable hue from a string (FNV-1a), saturation and brightness fixed so white text reads.
    public static func monogramTint(seed: String) -> Color {
        Color(hue: monogramHue(seed: seed), saturation: 0.55, brightness: 0.72)
    }

    /// The hue (0…1) of `monogramTint`: FNV-1a of the lowercased seed, so "GitHub.com" and
    /// "github.com" share a tint. Pure and stable across launches (no `hashValue`).
    nonisolated public static func monogramHue(seed: String) -> Double {
        var hash: UInt32 = 2_166_136_261
        for byte in seed.lowercased().utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Double(hash % 360) / 360
    }

    /// `#RGB`, `#RGBA`, `#RRGGBB` or `#RRGGBBAA` as a colour; nil when malformed.
    public static func color(hex: String) -> Color? {
        guard let rgba = parseHex(hex) else { return nil }
        return Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    /// Components 0…1 of a hex colour (`#` optional; 3, 4, 6 or 8 hex digits). Pure.
    nonisolated public static func parseHex(_ hex: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        // Only hex digits: `UInt64(_:radix:)` alone would accept a leading "+".
        guard text.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        if text.count == 3 || text.count == 4 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        let v = text.count == 6 ? (value << 8) | 0xFF : value
        return (Double((v >> 24) & 0xFF) / 255, Double((v >> 16) & 0xFF) / 255,
                Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}
