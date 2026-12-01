import Foundation
import SwiftUI
import Testing
@testable import QalmCore

struct TypeTileTests {
    private func components(_ hex: String) -> [Double]? {
        TypeTile.parseHex(hex).map { [$0.r, $0.g, $0.b, $0.a].map { ($0 * 255).rounded() } }
    }

    @Test func parsesEveryLength() {
        #expect(components("#559286") == [0x55, 0x92, 0x86, 255])
        #expect(components("559286") == [0x55, 0x92, 0x86, 255])
        #expect(components("#fff") == [255, 255, 255, 255])
        #expect(components("#F80") == [255, 0x88, 0, 255])
        #expect(components("#F808") == [255, 0x88, 0, 0x88])
        #expect(components("#11223380") == [0x11, 0x22, 0x33, 0x80])
        #expect(components("  #abcdef  ") == [0xAB, 0xCD, 0xEF, 255])
    }

    @Test(arguments: ["", "#", "#12", "#12345", "#1234567", "#123456789", "#GGGGGG", "+12345", "#+12345",
                      "#-12345", "0x1234", "#12 456", "#１２３４５６", "red"])
    func rejectsMalformed(hex: String) {
        #expect(TypeTile.parseHex(hex) == nil, "\(hex)")
        #expect(TypeTile.color(hex: hex) == nil, "\(hex)")
    }

    @Test func monogramTintIsStable() {
        // FNV-1a, not `hashValue`: the same site gets the same tint on every launch.
        let hue = TypeTile.monogramHue(seed: "github.com")
        #expect(hue == TypeTile.monogramHue(seed: "github.com"))
        #expect(hue == TypeTile.monogramHue(seed: "GitHub.com"))
        #expect(hue >= 0 && hue < 1)
        #expect(TypeTile.monogramHue(seed: "") == Double(2_166_136_261 % 360) / 360)
        #expect(TypeTile.monogramHue(seed: "a") == Double(((2_166_136_261 ^ 97) &* 16_777_619 as UInt32) % 360) / 360)
        let hues = Set(["github.com", "apple.com", "example.org", "swift.org", "duckduckgo.com"].map(TypeTile.monogramHue))
        #expect(hues.count >= 4)
        #expect(TypeTile.monogramTint(seed: "x") == TypeTile.monogramTint(seed: "X"))
    }

    @Test func kindEquality() {
        #expect(TypeTileKind.color(hex: "#fff") == .color(hex: "#fff"))
        #expect(TypeTileKind.monogram("G", seed: "github.com") != .monogram("G", seed: "gitlab.com"))
        #expect(TypeTileKind.symbol("number") != .color(hex: "#fff"))
    }
}
