import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmCapture

@Suite struct ColorContrastTests {
    @Test func luminanceEndsAndMiddle() {
        #expect(RGBColor.white.relativeLuminance == 1)
        #expect(RGBColor.black.relativeLuminance == 0)
        // sRGB #777777 is about 0.184.
        #expect(abs(RGBColor(hex: "#777777")!.relativeLuminance - 0.1845) < 0.001)
    }

    @Test func ratiosMatchTheWCAGFormula() {
        #expect(abs(ColorContrast.ratio(.white, .black) - 21) < 1e-9)
        #expect(ColorContrast.ratio(.white, .white) == 1)
        // Order does not matter.
        let a = RGBColor(hex: "#336699")!
        #expect(ColorContrast.ratio(a, .white) == ColorContrast.ratio(.white, a))
        // Well-known pairs: #767676 on white is 4.54, the lightest grey that passes AA.
        #expect(abs(ColorContrast.ratio(RGBColor(hex: "#767676")!, .white) - 4.54) < 0.01)
        #expect(abs(ColorContrast.ratio(RGBColor(hex: "#336699")!, .white) - 6.0) < 0.01)
    }

    @Test func gradesAndLabels() {
        #expect(ColorContrast.grade(21) == .aaa)
        #expect(ColorContrast.grade(7) == .aaa)
        #expect(ColorContrast.grade(4.6) == .aa)
        #expect(ColorContrast.grade(4.46) == .aa)          // shown as 4.5: graded as shown
        #expect(ColorContrast.grade(4.44) == .aaLarge)
        #expect(ColorContrast.grade(3) == .aaLarge)
        #expect(ColorContrast.grade(2.9) == .fail)
        #expect(ColorContrast.label(4.58) == "4.6 : 1 AA")
        #expect(ColorContrast.label(21) == "21.0 : 1 AAA")
        #expect(ColorContrast.label(1.2) == "1.2 : 1 Fail")
    }
}

@MainActor @Suite struct ColorCardTests {
    @Test func theCardShowsThePickAndTheRecentList() {
        let model = ColorCardModel(recent: ["#111111", "#336699", "#222222"], hex: "#336699", copied: .rgb)
        #expect(model.hex == "#336699")
        #expect(model.copied == .rgb)
        #expect(model.recent.count == 3)
        // A colour not in the list goes first.
        let fresh = ColorCardModel(recent: ["#111111"], hex: "#abcdef", copied: .hex)
        #expect(fresh.recent == ["#ABCDEF", "#111111"])
        #expect(fresh.hex == "#ABCDEF")
    }

    @Test func arrowsRetargetAndClearTheCheckmark() {
        let model = ColorCardModel(recent: ["#111111", "#222222", "#333333"], hex: "#111111", copied: .hex)
        model.retarget(by: 1)
        #expect(model.hex == "#222222")
        #expect(model.copied == nil)
        model.copied = .hsl
        model.retarget(by: 5)
        #expect(model.hex == "#333333")
        model.retarget(by: 1)                               // stops at the end
        #expect(model.hex == "#333333")
        model.retarget(by: -10)
        #expect(model.hex == "#111111")
        model.select(2)
        #expect(model.hex == "#333333")
        #expect(ColorCardLogic.retargeted(0, by: 1, count: 0) == 0)
    }

    @Test func keyMap() {
        #expect(ColorCardLogic.command(keyCode: 18, characters: "1", modifiers: [.command]) == .copy(.hex))
        #expect(ColorCardLogic.command(keyCode: 23, characters: "5", modifiers: [.command]) == .copy(.displayP3))
        #expect(ColorCardLogic.command(keyCode: 22, characters: "6", modifiers: [.command]) == nil)
        #expect(ColorCardLogic.command(keyCode: 18, characters: "1", modifiers: []) == nil)
        #expect(ColorCardLogic.command(keyCode: 123, characters: "", modifiers: []) == .retarget(-1))
        #expect(ColorCardLogic.command(keyCode: 124, characters: "", modifiers: []) == .retarget(1))
        #expect(ColorCardLogic.command(keyCode: 53, characters: "", modifiers: []) == .close)
        #expect(ColorCardLogic.size == CGSize(width: 300, height: 196))
    }

    @Test func shortTitlesForTheRows() {
        #expect(ColorFormat.allCases.map(\.shortTitle) == ["Hex", "RGB", "HSL", "SwiftUI", "Display P3"])
    }

    @Test func aPickTriggersTheCardWithTheCopiedFormat() {
        let rig = Rig()
        defer { rig.tearDown() }
        let sampler = FakeSampler()
        sampler.next = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        let service = ColorPickerService(context: rig.context, sampler: sampler, pasteboard: rig.pasteboard)
        var shown: [(String, ColorFormat)] = []
        service.onPicked = { shown.append(($0, $1)) }
        service.pick(format: .hsl)
        #expect(shown.count == 1)
        #expect(shown.first?.0 == "#336699")
        #expect(shown.first?.1 == .hsl)
        // A cancelled pick and a copy from the recent list do not open it.
        sampler.next = nil
        service.pick()
        _ = service.copy(hex: "#336699", format: .rgb)
        #expect(shown.count == 1)
    }
}
