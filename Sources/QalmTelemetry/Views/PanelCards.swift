import QalmCore
import SwiftUI

/// A titled card for the panels that are not one metric (advisor, network test, display info, spec).
struct PanelCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(HUDFormat.label(title)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(HUDMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
    }
}

/// Charge advisor (spec 10.7): plain advice, an optional "Tell me at" switch, a button to System Settings.
struct ChargeAdvisorCard: View {
    @Bindable var model: TelemetryModel

    var body: some View {
        PanelCard(title: "Charge advisor") {
            let lines = model.advice
            if lines.isEmpty {
                Text("Nothing to advise yet.").font(HUDFont.prose).foregroundStyle(HUDColor.textTertiary)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let glyph = line.tone.glyph {
                        Text(glyph).font(HUDFont.label).foregroundStyle(HUDColor.state(line.tone)).accessibilityHidden(true)
                    }
                    Text(line.text).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 12) {
                Toggle("Tell me at \(model.advisorLevel)%", isOn: $model.advisorNotify)
                    .toggleStyle(.hud).font(HUDFont.body)
                    .frame(maxWidth: 240)
                Spacer(minLength: 0)
                Button("Battery settings") { model.openSystemSettings() }.buttonStyle(.hudSecondary)
            }
        }
    }
}

/// Network quality test (spec 10.6): Run and Cancel, the four numbers, the last ten runs.
struct NetworkTestCard: View {
    var model: NetworkTestModel

    var body: some View {
        PanelCard(title: "Network quality") {
            HStack(spacing: 10) {
                if model.isRunning {
                    Button("Cancel") { model.cancel() }.buttonStyle(.hudSecondary)
                    Text("Testing, about 15 seconds").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                } else {
                    Button("Run test") { Task { await model.start() } }.buttonStyle(.hudPrimary)
                    stateText
                }
                Spacer(minLength: 0)
            }
            if let result = model.latest {
                HStack(alignment: .top, spacing: 18) {
                    HUDReadout(label: "Download", value: number(result.downloadMbps), unit: "Mbit/s", spokenUnit: "megabits per second")
                    HUDReadout(label: "Upload", value: number(result.uploadMbps), unit: "Mbit/s", spokenUnit: "megabits per second")
                    HUDReadout(label: "Responsiveness", value: result.responsivenessRPM.map { String(Int($0.rounded())) } ?? "--",
                               unit: "RPM", spokenUnit: "round trips per minute")
                    HUDReadout(label: "Base RTT", value: result.baseRTTMilliseconds.map { String(Int($0.rounded())) } ?? "--",
                               unit: "ms", spokenUnit: "milliseconds")
                }
                if let grade = result.responsivenessGrade {
                    Text("Under load the connection feels \(grade.lowercased()). A low grade with fast speeds points at the Wi-Fi or router, not the site.")
                        .font(HUDFont.prose).foregroundStyle(HUDColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if !model.isRunning {
                Text("Measures download, upload, responsiveness and latency with Apple's own tool. It runs only when you press Run test.")
                    .font(HUDFont.prose).foregroundStyle(HUDColor.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            if model.results.count > 1 {
                SectionHeading(title: "Last \(model.results.count) runs")
                ForEach(model.results) { run in
                    HStack {
                        Text(run.date, style: .time).foregroundStyle(HUDColor.textTertiary)
                        Spacer()
                        Text("↓ \(number(run.downloadMbps))  ↑ \(number(run.uploadMbps)) Mbit/s")
                            .foregroundStyle(HUDColor.textPrimary)
                    }
                    .font(HUDFont.micro).monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private var stateText: some View {
        switch model.state {
        case .failed(let message):
            Text(message).font(HUDFont.body).foregroundStyle(HUDColor.warning).lineLimit(2)
        case .cancelled:
            Text("Cancelled").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
        default:
            EmptyView()
        }
    }

    private func number(_ value: Double) -> String { String(Int(value.rounded())) }
}

/// Display info panel (spec 10.12): identity and mode list; the EDID block stays hidden (unverified).
struct DisplayInfoCard: View {
    var model: TelemetryModel
    @State private var displays: [DisplayDescription] = []

    var body: some View {
        PanelCard(title: "Display info") {
            ForEach(displays) { display in
                VStack(alignment: .leading, spacing: 4) {
                    Text(display.name).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
                    if let current = display.current {
                        Text("Now \(current.label)").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                    }
                    Text("\(display.modes.count) modes").font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                    modeList(display)
                }
                .accessibilityElement(children: .contain)
            }
            if displays.isEmpty {
                Text("No display information available.").font(HUDFont.prose).foregroundStyle(HUDColor.textTertiary)
            }
        }
        .onAppear { displays = model.displayModes.displays() }
    }

    private func modeList(_ display: DisplayDescription) -> some View {
        DisclosureGroup("All modes") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(display.modes) { mode in
                    Text((mode.isCurrent ? "● " : "  ") + mode.label)
                        .font(HUDFont.micro).monospacedDigit()
                        .foregroundStyle(mode.isCurrent ? HUDColor.accent : HUDColor.textSecondary)
                }
            }
            .padding(.top, 4)
        }
        .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
    }
}

/// Entry to the spec card (spec 10.9) on the System page.
struct SpecCardLauncher: View {
    var model: TelemetryModel

    var body: some View {
        PanelCard(title: "Spec card") {
            Text("A shareable card with this Mac's model, live gauges, battery health, uptime and SSD wear. No serial number or other identifier is on it.")
                .font(HUDFont.prose).foregroundStyle(HUDColor.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Make spec card") { model.openSpecCard() }.buttonStyle(.hudPrimary)
        }
    }
}
