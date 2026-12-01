import CoreGraphics
import Foundation
import Testing
@testable import QalmCore

struct MiniScreenSpecTests {
    private let frame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

    @Test func unitRectIsRelativeToTheFrame() {
        let unit = MiniScreenSpec.unitRect(CGRect(x: 1440, y: 25, width: 960, height: 1055), in: frame)
        #expect(unit.minX == 0)
        #expect(abs(unit.minY - 25.0 / 1080) < 1e-9)
        #expect(unit.width == 0.5)
        #expect(abs(unit.height - 1055.0 / 1080) < 1e-9)
        #expect(MiniScreenSpec.unitRect(CGRect(x: 0, y: 0, width: 10, height: 10), in: .zero) == .zero)
    }

    @Test func placeScalesBackAndRoundTrips() {
        let rect = CGRect(x: 1920, y: 270, width: 480, height: 540)
        let unit = MiniScreenSpec.unitRect(rect, in: frame)
        let placed = MiniScreenSpec.place(unit, in: CGSize(width: 320, height: 180))
        #expect(placed == CGRect(x: 80, y: 45, width: 80, height: 90))
        let back = MiniScreenSpec.place(unit, in: frame.size).offsetBy(dx: frame.minX, dy: frame.minY)
        #expect(back == rect)
    }

    @Test(arguments: [
        (CGRect(x: 0, y: 0.03, width: 1, height: 0.97), "the whole screen"),
        (CGRect(x: 0, y: 0.03, width: 0.5, height: 0.97), "the left half"),
        (CGRect(x: 0.5, y: 0.03, width: 0.5, height: 0.97), "the right half"),
        (CGRect(x: 0, y: 0.03, width: 1.0 / 3, height: 0.97), "the left third"),
        (CGRect(x: 1.0 / 3, y: 0.03, width: 2.0 / 3, height: 0.97), "the right two thirds"),
        (CGRect(x: 0, y: 0.03, width: 1, height: 0.485), "the top half"),
        (CGRect(x: 0, y: 0.515, width: 1, height: 0.485), "the bottom half"),
        (CGRect(x: 0, y: 0.03, width: 0.5, height: 0.485), "the top-left quarter"),
        (CGRect(x: 0.5, y: 0.515, width: 0.5, height: 0.485), "the bottom-right quarter"),
        (CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), "the centre"),
        (CGRect(x: 1.0 / 3, y: 0.03, width: 1.0 / 3, height: 0.97), "the centre third"),
        // A Dock on the left or at the bottom shifts the edges a little.
        (CGRect(x: 0.05, y: 0.03, width: 0.475, height: 0.97), "the left half"),
        (CGRect(x: 0, y: 0.03, width: 0.5, height: 0.9), "the left half"),
        (CGRect(x: 0, y: 0.47, width: 1, height: 0.45), "the bottom half"),
        (CGRect.zero, "the centre"),
    ])
    func placementWords(unit: CGRect, words: String) {
        #expect(MiniScreenSpec.placementWords(unit) == words, "\(unit)")
    }

    @Test func spokenDescription() {
        var spec = MiniScreenSpec(aspect: 16.0 / 9, ghost: CGRect(x: 0, y: 0.03, width: 0.5, height: 0.97), name: "Studio Display")
        spec.windows = [.init(frame: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3))]
        #expect(spec.spokenDescription == "Studio Display, Window will fill the left half, 1 window")
        #expect(MiniScreenSpec(aspect: 1.6).spokenDescription == "Display")
    }

    @Test func dimOpacityIsClamped() {
        #expect(MiniScreenSpec.dimOpacity(percent: 0) == 0)
        #expect(abs(MiniScreenSpec.dimOpacity(percent: 50) - 0.425) < 1e-12)
        #expect(abs(MiniScreenSpec.dimOpacity(percent: 100) - 0.85) < 1e-12)
        #expect(MiniScreenSpec.dimOpacity(percent: 250) == MiniScreenSpec.dimOpacity(percent: 100))
        #expect(MiniScreenSpec.dimOpacity(percent: -5) == 0)
    }
}
