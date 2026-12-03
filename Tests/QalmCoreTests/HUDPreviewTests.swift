import AppKit
import Foundation
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmCore

/// Geometry checks for the Island components, and the offscreen preview renderer: with
/// `QALM_PREVIEW_DIR` set, `swift test --filter HUDPreview` writes `ui-*.png` there.
@MainActor
@Suite struct HUDPreviewTests {
    @Test func brandMarkGeometryFallsOffAndSimplifies() {
        let big = HUDBrandMark.geometry(size: 32)
        #expect(big.rings.count == 2 && big.rings[1].stroke < big.rings[0].stroke && big.rings[1].alpha < big.rings[0].alpha)
        let glyph = HUDBrandMark.geometry(size: 18)
        #expect(glyph.rings.count == 2 && glyph.rings[1].alpha == 0.55)
        #expect(HUDBrandMark.geometry(size: 10).rings.count == 1)
        let template = HUDBrandMark.templateImage(size: 18)
        #expect(template.isTemplate && template.size == NSSize(width: 18, height: 18))
    }

    @Test func islandLabelsAreDrawnLowercaseAndNativeBadgesKeepSentenceCase() {
        #expect(HUDFormat.label("MIC LIVE") == "mic live")
        #expect(HUDFont.labelCase == .lowercase)
        #expect(StatusBadge("Mic live", state: .caution).spokenText == "Mic live, Caution")
    }

    @Test func barGaugeClamps() {
        #expect(HUDBarGauge.clamped(1.4) == 1 && HUDBarGauge.clamped(.nan) == 0 && HUDBarGauge.clamped(-1) == 0)
        #expect(HUDBarGauge.tickStops == [0, 0.25, 0.5, 0.75, 1])
    }

    // MARK: Preview rendering

    private struct Sample: View {
        var body: some View {
            NativePanel(title: "Telemetry", badge: .system(.normal), captions: ["14:02:11"],
                        footer: PanelFooter(context: "SRC IOKit · 1.0 Hz · 600/600",
                                            keyHints: [KeyHint(keys: ["⌃", "⌥", "D"], action: "Open")])) {
                VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
                    HStack(spacing: NativeMetrics.spacing) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Battery temperature").font(.caption).foregroundStyle(.secondary)
                            Text("31.2 °C").font(.title2).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .nativeCard()
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Power in").font(.caption).foregroundStyle(.secondary)
                            Text("21.6 W").font(.title2).monospacedDigit()
                            HStack(spacing: 6) {
                                StatusBadge("Charging", state: .normal)
                                TagLabel("Estimated")
                                TagLabel("Mic live", tint: .warning)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .nativeCard()
                    }
                    HStack(spacing: 14) {
                        StatusBadge("Normal", state: .normal)
                        StatusBadge("Caution", state: .caution)
                        StatusBadge("Warning", state: .warning)
                        Spacer()
                        Button("Cancel") {}
                        Button("Export") {}.buttonStyle(.borderedProminent)
                    }
                    HStack(spacing: 16) {
                        Toggle("Haptics", isOn: .constant(true))
                        ShortcutText(["⌃", "⌥", "Space"])
                    }
                    Text("Selected row").nativeRow(selected: true)
                }
                .padding(NativeMetrics.padding)
            }
        }
    }

    /// Through the render kit's offscreen `NSHostingView` (the toggle and buttons draw for real).
    private func render<V: View>(_ view: V, dark: Bool, name: String, dir: URL, size: CGSize) throws {
        try Render.write(view, to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"), size: size,
                         variant: dark ? .dark : .light, backdrop: .flat, frame: .window(cornerRadius: 0), margin: 0)
    }

    @Test func renderPreviews() throws {
        guard let path = ProcessInfo.processInfo.environment["QALM_PREVIEW_DIR"] else { return }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            try render(Sample(), dark: dark, name: "ui-panel", dir: dir, size: CGSize(width: 520, height: 400))
            try render(
                HStack(spacing: 28) {
                    HUDBrandMark(size: 14); HUDBrandMark(size: 18); HUDBrandMark(size: 32, tint: .accent)
                    HUDBrandMark(size: 64, tint: .accent)
                }.padding(24),
                dark: dark, name: "ui-mark", dir: dir, size: CGSize(width: 260, height: 110))
        }
    }
}
