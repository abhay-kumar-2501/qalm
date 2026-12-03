import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

@MainActor
@Suite struct HUDComponentTests {
    // MARK: Bar gauge

    @Test func coreBarHeightsAndGroups() {
        #expect(HUDCoreBars.heights([0, 50, 100, 150, -5, .nan], count: 7, height: 10) == [0, 5, 10, 10, 0, 0, 0])
        #expect(HUDCoreBars.heights([], count: 0, height: 10).isEmpty)
        let split = HUDCoreBars.groups(count: 10, performanceCores: 4)
        #expect(split.performance == 0..<4 && split.efficiency == 4..<10)
        let unknown = HUDCoreBars.groups(count: 10, performanceCores: nil)
        #expect(unknown.performance == 0..<10 && unknown.efficiency.isEmpty)
        #expect(HUDCoreBars.groups(count: 3, performanceCores: 8).performance == 0..<3)
        #expect(HUDCoreBars.Style.compact.height == 10)
        #expect(HUDCoreBars.spokenValue([10, 30]) == "2 cores, average 20 percent")
        #expect(HUDCoreBars.spokenValue([]) == "unknown")
    }

    @Test func menuBarReadoutFontIsElevenPointMono() {
        let font = HUDFont.menuBarReadout
        #expect(font.pointSize == 11)
        #expect(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    @Test func barGaugeLitSegments() {
        #expect(HUDBarGauge.litSegments(level: 0) == 0)
        #expect(HUDBarGauge.litSegments(level: 1) == 20)
        #expect(HUDBarGauge.litSegments(level: 0.5) == 10)
        #expect(HUDBarGauge.litSegments(level: 0.524) == 10)
        #expect(HUDBarGauge.litSegments(level: 0.526) == 11)
        #expect(HUDBarGauge.litSegments(level: -3) == 0)
        #expect(HUDBarGauge.litSegments(level: 7) == 20)
        #expect(HUDBarGauge.litSegments(level: .nan) == 0)
        #expect(HUDBarGauge.totalWidth == 79)
    }

    // MARK: Readout text

    @Test func spokenUnits() {
        #expect(HUDAccessibilityText.spokenUnit(.celsius) == "degrees Celsius")
        #expect(HUDAccessibilityText.spokenUnit(.watts) == "watts")
        #expect(HUDAccessibilityText.spokenUnit(.percent) == "percent")
        #expect(HUDAccessibilityText.spokenUnit(.bytesPerSecond) == "bytes per second")
        #expect(HUDAccessibilityText.spokenUnit(.none) == "")
        #expect(HUDAccessibilityText.spokenUnit(.custom("rpm")) == "rpm")
    }

    @Test func readoutPhrase() {
        #expect(HUDAccessibilityText.phrase(label: "Battery temperature", value: "31.2", unit: .celsius, state: .normal)
                == "Battery temperature, 31.2 degrees Celsius, normal")
        #expect(HUDAccessibilityText.phrase(label: "Lid", value: "OPEN", unit: "", state: nil) == "Lid, OPEN")
        #expect(HUDAccessibilityText.phrase(label: "Power", value: "-8.3", unit: .watts, state: .caution)
                == "Power, -8.3 watts, caution")
    }

    @Test func stateColoursAndTitles() {
        // Bridge: state colours forward to the active Lumen theme (ThemeBridgeTests checks the hex).
        let lumen = ThemeRegistry.active.dark
        #expect(hex(MetricState.normal.color, dark: true) == lumen.normal
                && hex(MetricState.caution.color, dark: true) == lumen.caution
                && hex(MetricState.warning.color, dark: true) == lumen.warning)
        #expect(MetricState.caution.title == "Caution" && MetricState.warning.title == "Warning")
        #expect(MetricState.normal.symbolName != MetricState.caution.symbolName
                && MetricState.caution.symbolName != MetricState.warning.symbolName)
        #expect(hex(HUDTint.caution.systemColor, dark: false) == ThemeRegistry.active.light.caution
                && hex(HUDTint.warning.systemColor, dark: false) == ThemeRegistry.active.light.warning)
    }

    @Test func statusBadgeSpokenText() {
        #expect(StatusBadge("Charging", state: .normal).spokenText == "Charging")
        #expect(StatusBadge("Mic live", state: .caution).spokenText == "Mic live, Caution")
        #expect(StatusBadge("Hot", state: .warning).spokenText == "Hot, Warning")
    }

    // MARK: Header, brand, ticks

    @Test func panelBadgeText() {
        #expect(PanelBadge.system(.normal).text == "System normal")
        #expect(PanelBadge.system(.caution).text == "System caution" && PanelBadge.system(.caution).state == .caution)
    }

    @Test func brandMarkTemplateImage() {
        let image = HUDBrandMark.templateImage(size: 18)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    @Test func tickRuler() {
        let ticks = HUDTickRuler.ticks(width: 80)
        #expect(ticks.count == 11)                       // 0, 8, ... 80
        #expect(ticks.filter(\.major).map(\.x) == [0, 40, 80])
        #expect(HUDTickRuler.ticks(width: 0).isEmpty)
    }

    @Test func keycapSpokenNames() {
        #expect(ShortcutText.spoken("⌃") == "Control")
        #expect(ShortcutText.spoken("Space") == "Space")
    }

    // MARK: Render smoke tests

    @Test func viewsRenderWithoutCrashing() {
        let view = NativePanel(title: "Telemetry", badge: .system(.caution), captions: ["14:02:11"],
                               footer: PanelFooter(context: "SRC IOKit · 1.0 Hz",
                                                   keyHints: [KeyHint(keys: ["⌃", "Space"], action: "Open")])) {
            VStack {
                StatusBadge("Charging", state: .normal)
                TagLabel("Estimated")
                TagLabel("Mic live", tint: .warning)
                ShortcutText(["⌃", "⌥", "D"])
                HUDBarGauge(level: 0.4)
                HUDTickRuler()
                Button("Go") {}.buttonStyle(.hudPrimary)
                Toggle("Ripple", isOn: .constant(true)).toggleStyle(.hud)
                Text("Row").nativeRow(selected: true)
                Text("Card").nativeCard()
                HUDBrandMark()
            }
        }
        .frame(width: 320, height: 360)
        for rendering in [HUDRendering.standard,
                          HUDRendering(accessibility: HUDAccessibility(reduceMotion: true, increaseContrast: true))] {
            let renderer = ImageRenderer(content: view.hudRendering(rendering))
            #expect(renderer.cgImage != nil)
        }
    }
}
