import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

/// Geometry checks for the calm components, and the offscreen preview renderer: with
/// `QALM_PREVIEW_DIR` set, `swift test --filter HUDPreview` writes `ui-*.png` there.
@MainActor
@Suite struct HUDPreviewTests {
    private func samples(_ values: [Double]) -> [MetricSample] {
        let start = Date(timeIntervalSince1970: 1_000_000)
        return values.enumerated().map { MetricSample(date: start.addingTimeInterval(Double($0.offset) * 30), value: $0.element) }
    }

    @Test func monotoneCurveNeverOvershoots() {
        let pts = [CGPoint(x: 0, y: 10), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 0),
                   CGPoint(x: 40, y: 30), CGPoint(x: 50, y: 29)]
        let segments = HUDSparklineGeometry.monotoneSegments(pts)
        #expect(segments.count == pts.count - 1)
        for (i, s) in segments.enumerated() {
            let lo = min(pts[i].y, pts[i + 1].y), hi = max(pts[i].y, pts[i + 1].y)
            for c in [s.c1, s.c2] { #expect(c.y >= lo - 1e-9 && c.y <= hi + 1e-9, "segment \(i)") }
            #expect(s.end == pts[i + 1])
        }
        #expect(HUDSparklineGeometry.monotoneSegments([CGPoint(x: 1, y: 1)]).isEmpty)
    }

    @Test func brandMarkGeometryFallsOffAndSimplifies() {
        let big = HUDBrandMark.geometry(size: 32)
        #expect(big.rings.count == 2 && big.rings[1].stroke < big.rings[0].stroke && big.rings[1].alpha < big.rings[0].alpha)
        let glyph = HUDBrandMark.geometry(size: 18)
        #expect(glyph.rings.count == 2 && glyph.rings[1].alpha == 0.55)
        #expect(HUDBrandMark.geometry(size: 10).rings.count == 1)
        let menu = HUDBrandMark.menuBarTemplateImage()
        #expect(menu.isTemplate && menu.size == NSSize(width: 18, height: 18))
    }

    @Test func labelsAreDrawnLowercaseFromTheOriginalString() {
        #expect(HUDFormat.label("MIC LIVE") == "mic live")
        #expect(HUDFont.labelCase == .lowercase)
        #expect(HUDChip("MIC LIVE", state: .caution).spokenText == "MIC LIVE")
        #expect(HUDHeader.displayTitle("Telemetry") == "qalm · telemetry")
    }

    @Test func barGaugeClamps() {
        #expect(HUDBarGauge.clamped(1.4) == 1 && HUDBarGauge.clamped(.nan) == 0 && HUDBarGauge.clamped(-1) == 0)
        #expect(HUDBarGauge.tickStops == [0, 0.25, 0.5, 0.75, 1])
    }

    // MARK: Preview rendering

    private struct Sample: View {
        let s: [MetricSample]
        let s2: [MetricSample]
        var body: some View {
            HUDPanel(title: "Telemetry", stateChip: .system(.normal), captions: ["14:02:11"],
                     status: HUDStatusLine(context: "SRC IOKit · 1.0 Hz · 600/600",
                                           keyHints: [HUDKeyHint(keys: ["⌃", "⌥", "D"], action: "Open")])) {
                VStack(alignment: .leading, spacing: HUDMetrics.cardGap) {
                    HStack(spacing: HUDMetrics.cardGap) {
                        card {
                            HUDReadout(label: "Battery temperature", value: "31.2", unit: "°C", delta: .up, state: .normal)
                            HUDSparkline(samples: s, secondary: s2, unit: .celsius, label: "Battery temperature")
                                .frame(height: 56)
                        }
                        card {
                            HUDReadout(label: "Power in", value: "21.6", unit: "W", state: .caution)
                            HUDBarGauge(level: 0.62, tint: .caution, label: "Charge")
                            HStack(spacing: 6) {
                                HUDChip("Charging", state: .normal)
                                HUDChip("Estimated")
                                HUDChip("MIC LIVE", state: .warning)
                            }
                        }
                    }
                    HStack(spacing: 14) {
                        HUDStatusLight(rings: 0, lit: false)
                        HUDStatusLight(state: .normal)
                        HUDStatusLight(state: .caution)
                        HUDStatusLight(state: .warning)
                        Spacer()
                        Button("Cancel") {}.buttonStyle(.hudSecondary)
                        Button("Export") {}.buttonStyle(.hudPrimary)
                    }
                    HStack(spacing: 16) {
                        Toggle("Ripple", isOn: .constant(true)).toggleStyle(.hud)
                        Toggle("Sound", isOn: .constant(false)).toggleStyle(.hud)
                        HUDKeycap("⌃"); HUDKeycap("⌥"); HUDKeycap("Space")
                    }
                    Text("Selected row").hudListRow(selected: true)
                        .font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary)
                }
                .padding(HUDMetrics.panelMargin)
            }
        }

        func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
            VStack(alignment: .leading, spacing: 10, content: content)
                .padding(HUDMetrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        }
    }

    private func render<V: View>(_ view: V, dark: Bool, name: String, dir: URL, size: CGSize) throws {
        let framed = view
            .frame(width: size.width, height: size.height)
            .background(HUDColor.panel)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.cgImage else { Issue.record("render failed: \(name)"); return }
        let rep = NSBitmapImageRep(cgImage: image)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }

    @Test func renderPreviews() throws {
        guard let path = ProcessInfo.processInfo.environment["QALM_PREVIEW_DIR"] else { return }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = samples([30.1, 30.4, 30.2, 30.9, 31.4, 31.2, 31.8, 31.5, 31.2, 31.6, 31.2, 31.9])
        let b = samples([29.5, 29.6, 29.9, 30.0, 30.2, 30.1, 30.3, 30.6, 30.4, 30.7, 30.5, 30.6])
        for dark in [false, true] {
            try render(Sample(s: a, s2: b), dark: dark, name: "ui-panel", dir: dir, size: CGSize(width: 520, height: 400))
            try render(
                HStack(spacing: 28) {
                    HUDBrandMark(size: 14); HUDBrandMark(size: 18); HUDBrandMark(size: 32, tint: .accent)
                    HUDBrandMark(size: 64, tint: .accent)
                }.padding(24),
                dark: dark, name: "ui-mark", dir: dir, size: CGSize(width: 260, height: 110))
        }
    }
}
