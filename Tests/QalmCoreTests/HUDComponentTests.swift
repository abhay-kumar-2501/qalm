import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

@MainActor
@Suite struct HUDComponentTests {
    private func samples(_ values: [Double], step: TimeInterval = 60) -> [MetricSample] {
        let start = Date(timeIntervalSince1970: 1_000_000)
        return values.enumerated().map { MetricSample(date: start.addingTimeInterval(Double($0.offset) * step), value: $0.element) }
    }

    // MARK: Sparkline

    @Test func sparklineGeometryEmptyAndSingle() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 40)
        #expect(HUDSparklineGeometry.points(samples: [], in: rect).isEmpty)
        let one = HUDSparklineGeometry.points(samples: samples([5]), in: rect)
        #expect(one == [CGPoint(x: 100, y: 20)])
    }

    @Test func sparklineGeometryFlatSeriesIsCentred() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 40)
        let pts = HUDSparklineGeometry.points(samples: samples([3, 3, 3]), in: rect)
        #expect(pts.count == 3)
        #expect(pts.allSatisfy { $0.y == 20 })
        #expect(pts.first?.x == 0 && pts.last?.x == 100)
    }

    @Test func sparklineGeometryScales() {
        let rect = CGRect(x: 10, y: 0, width: 100, height: 40)
        let pts = HUDSparklineGeometry.points(samples: samples([0, 5, 10]), in: rect)
        #expect(pts == [CGPoint(x: 10, y: 40), CGPoint(x: 60, y: 20), CGPoint(x: 110, y: 0)])
        // An explicit range wider than the data leaves headroom.
        let wide = HUDSparklineGeometry.points(samples: samples([5]), in: rect, range: 0...10)
        #expect(wide.first?.y == 20)
    }

    @Test func sparklineSummary() {
        let s = samples([31.0, 29.8, 33.1, 32.0], step: 200)   // 600 s
        #expect(HUDSparklineGeometry.summary(samples: s) == "last 10 minutes: minimum 29.8, maximum 33.1")
        #expect(HUDSparklineGeometry.summary(samples: []) == "no data")
        #expect(HUDSparklineGeometry.spanPhrase(45) == "last 45 seconds")
        #expect(HUDSparklineGeometry.spanPhrase(60) == "last 1 minute")
        #expect(HUDSparklineGeometry.spanPhrase(7200) == "last 2 hours")
        #expect(HUDSparklineGeometry.spanPhrase(0) == "latest reading")
    }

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

    @Test func readoutFromDescriptor() {
        let d = MetricDescriptor(id: "thermal.battery", category: .thermal, title: "Battery temperature",
                                 shortLabel: "BAT°", unit: .celsius, source: .publicAPI("x"), maxDemand: .ambient,
                                 warnAbove: 40, criticalAbove: 45, fractionDigits: 1)
        let r = HUDReadout(31.24, descriptor: d)
        #expect(r.value == "31.2" && r.unit == "°C" && r.state == .normal)
        #expect(r.spokenPhrase == "Battery temperature, 31.2 degrees Celsius, normal")
        let hot = HUDReadout(46, descriptor: d)
        #expect(hot.state == .warning && hot.state?.glyph == "✕")
        #expect(HUDReadout.split("842\(HUDFormat.thinSpace)kB/s") == ("842", "kB/s"))
        #expect(HUDReadout.split("ON") == ("ON", ""))
    }

    // MARK: Header, brand, ticks

    @Test func headerTitle() {
        #expect(HUDHeader.displayTitle("Telemetry") == "qalm · telemetry")
        #expect(HUDStateChip.system(.normal).text == "SYS NORMAL")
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
        #expect(HUDKeycap.spoken("⌃") == "Control")
        #expect(HUDKeycap.spoken("Space") == "Space")
    }

    // MARK: Render smoke tests

    @Test func viewsRenderWithoutCrashing() {
        let s = samples([30, 31, 32, 31.5])
        let view = HUDPanel(title: "Telemetry", stateChip: .system(.caution), captions: ["14:02:11"],
                            status: HUDStatusLine(context: "SRC IOKit · 1.0 Hz",
                                                  keyHints: [HUDKeyHint(keys: ["⌃", "Space"], action: "Open")]),
                            showsGrid: true) {
            VStack {
                HUDReadout(label: "Power", value: "8.3", unit: "W", delta: .up, state: .caution)
                HUDSparkline(samples: s, secondary: s, unit: .celsius)
                HUDBarGauge(level: 0.4)
                HUDChip("Charging", state: .normal)
                HUDTickRuler()
                Button("Go") {}.buttonStyle(.hudPrimary)
                Toggle("Glow", isOn: .constant(true)).toggleStyle(.hud)
                Text("Row").hudListRow(selected: true).hudBoot(row: 2)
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
