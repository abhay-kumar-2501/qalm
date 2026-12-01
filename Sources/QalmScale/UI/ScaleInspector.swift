import QalmCore
import SwiftUI

/// The inspector popover (design spec 1.6, 280 wide): raw numbers and device facts.
struct ScaleInspector: View {
    @Bindable var session: ScaleSession
    var maxRaw: Double
    var openAbout: () -> Void

    static let width: CGFloat = 280
    static let height: CGFloat = 650

    var body: some View {
        Form {
            Section("Reading") {
                row("Raw (filtered)", String(format: "%.2f", session.reading.filtered))
                row("Tare", session.reading.tare.map { String(format: "%.2f", $0) } ?? "None")
                row("Net", String(format: "%.2f g", session.reading.net))
                row("Noise", String(format: "σ %.2f, limit %.2f", session.reading.noise, session.reading.noiseLimit))
                row("Gain", String(format: "%.3f", session.calibration?.gain ?? 1))
                row("Calibrated range", session.calibration?.range.map {
                    String(format: "%.3g to %.3g g", $0.lowerBound, $0.upperBound)
                } ?? "None")
                if let calibration = session.calibration {
                    LabeledContent("Calibrated on") {
                        HStack(spacing: 6) {
                            if session.needsRecheck { TagLabel("Re-check", tint: .caution) }
                            Text("\(calibration.date.formatted(.dateTime.day().month(.abbreviated))) · \(calibration.osBuild)")
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            Section("Device") {
                row("Engine", session.mode == .contactForce ? "Contact frames" : "Pressure events")
                row("Trackpad", session.surface.map { $0.isBuiltIn ? "Built-in" : "External" } ?? "Unknown")
                row("Frame rate", session.frameRate.map { String(format: "%.0f Hz", $0) } ?? "None yet")
                row("Surface", surfaceText)
                row("Device family", session.calibration?.deviceFamilyID.map(String.init) ?? "Unknown")
                row("Over-range limit", String(format: "%.0f g raw", maxRaw))
                Button("About this scale", action: openAbout)
                    .buttonStyle(.link)
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width, height: Self.height)
    }

    private var surfaceText: String {
        guard let surface = session.surface else { return "Unknown" }
        guard surface.widthMillimeters > 0, surface.heightMillimeters > 0 else { return surface.isBuiltIn ? "Built-in" : "External" }
        return String(format: "%.1f × %.1f mm", surface.widthMillimeters, surface.heightMillimeters)
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}
