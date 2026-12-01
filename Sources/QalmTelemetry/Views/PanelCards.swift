import QalmCore
import SwiftUI

/// A titled card for the panels that are not one metric (advisor, network test, display info, spec).
struct PanelCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeCard()
    }
}

/// Charge advisor (spec 10.7): plain advice, an optional "Tell me at" switch, a button to System Settings.
struct ChargeAdvisorCard: View {
    @Bindable var model: TelemetryModel

    var body: some View {
        PanelCard(title: "Charge advisor") {
            let lines = model.advice
            if lines.isEmpty {
                Text("Nothing to advise yet.").font(.body).foregroundStyle(.secondary)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if line.tone != .normal {
                        Image(systemName: line.tone.symbolName).foregroundStyle(line.tone.color).accessibilityHidden(true)
                    }
                    Text(line.text).font(.body).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 12) {
                Toggle("Tell me at \(model.advisorLevel)%", isOn: $model.advisorNotify)
                    .toggleStyle(.switch)
                    .frame(maxWidth: 240)
                Spacer(minLength: 0)
                Button("Battery settings") { model.openSystemSettings() }.buttonStyle(.bordered)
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
                    Button("Cancel") { model.cancel() }.buttonStyle(.bordered)
                    ProgressView().controlSize(.small)
                    Text("Testing, about 15 seconds").font(.body).foregroundStyle(.secondary)
                } else {
                    Button("Run test") { Task { await model.start() } }.buttonStyle(.borderedProminent)
                    stateText
                }
                Spacer(minLength: 0)
            }
            if let result = model.latest {
                HStack(alignment: .top, spacing: 18) {
                    ValueReadout(label: "Download", value: number(result.downloadMbps), unit: "Mbit/s", spokenUnit: "megabits per second")
                    ValueReadout(label: "Upload", value: number(result.uploadMbps), unit: "Mbit/s", spokenUnit: "megabits per second")
                    ValueReadout(label: "Responsiveness", value: result.responsivenessRPM.map { String(Int($0.rounded())) } ?? "--",
                               unit: "RPM", spokenUnit: "round trips per minute")
                    ValueReadout(label: "Base RTT", value: result.baseRTTMilliseconds.map { String(Int($0.rounded())) } ?? "--",
                               unit: "ms", spokenUnit: "milliseconds")
                }
                if let grade = result.responsivenessGrade {
                    Text("Under load the connection feels \(grade.lowercased()). A low grade with fast speeds points at the Wi-Fi or router, not the site.")
                        .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if !model.isRunning {
                Text("Measures download, upload, responsiveness and latency with Apple's own tool. It runs only when you press Run test.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.results.count > 1 {
                SectionHeading(title: "Last \(model.results.count) runs")
                ForEach(model.results) { run in
                    HStack {
                        Text(run.date, style: .time).foregroundStyle(.secondary)
                        Spacer()
                        Text("↓ \(number(run.downloadMbps))  ↑ \(number(run.uploadMbps)) Mbit/s")
                            .foregroundStyle(.primary)
                    }
                    .font(.callout).monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private var stateText: some View {
        switch model.state {
        case .failed(let message):
            Label(message, systemImage: MetricState.warning.symbolName).font(.body).foregroundStyle(.red).lineLimit(2)
        case .cancelled:
            Text("Cancelled").font(.body).foregroundStyle(.secondary)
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
                    Text(display.name).font(.body.weight(.semibold))
                    if let current = display.current {
                        Text("Now \(current.label)").font(.body).foregroundStyle(.secondary)
                    }
                    Text("\(display.modes.count) modes").font(.caption).foregroundStyle(.secondary)
                    modeList(display)
                }
                .accessibilityElement(children: .contain)
            }
            if displays.isEmpty {
                Text("No display information available.").font(.body).foregroundStyle(.secondary)
            }
        }
        .onAppear { displays = model.displayModes.displays() }
    }

    private func modeList(_ display: DisplayDescription) -> some View {
        DisclosureGroup("All modes") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(display.modes) { mode in
                    Label {
                        Text(mode.label).monospacedDigit()
                    } icon: {
                        Image(systemName: "checkmark").opacity(mode.isCurrent ? 1 : 0)
                    }
                    .font(.caption)
                    .foregroundStyle(mode.isCurrent ? Color.accentColor : Color.secondary)
                    .accessibilityAddTraits(mode.isCurrent ? .isSelected : [])
                }
            }
            .padding(.top, 4)
        }
        .font(.callout)
    }
}

/// Entry to the spec card (spec 10.9) on the System page.
struct SpecCardLauncher: View {
    var model: TelemetryModel

    var body: some View {
        PanelCard(title: "Spec card") {
            Text("A shareable card with this Mac's model, live gauges, battery health, uptime and SSD wear. No serial number or other identifier is on it.")
                .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Make spec card") { model.openSpecCard() }.buttonStyle(.borderedProminent)
        }
    }
}
