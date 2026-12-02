import QalmCore
import SwiftUI

/// One tool call in the transcript (spec 3.4): a 32 pt header with symbol, title, target, state
/// and duration; Input and Result when expanded; the live telemetry card for `read_telemetry`.
struct ToolCardView: View {
    let call: ToolCall
    let live: TelemetryLiveLink
    @State private var expanded = false
    @State private var showsFullResult = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static let inputLines = 8
    static let resultLines = 12

    private var shown: ToolPresentation { ToolPresentation(call) }
    private var telemetry: TelemetryCardContent? {
        guard call.name == ReadTelemetryTool.name, call.state == .succeeded, let output = call.output else { return nil }
        return TelemetryCardContent(resultText: output)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let telemetry {
                Divider()
                TelemetryCardView(cardID: call.id, content: telemetry, live: live)
                    .padding(10)
            }
            if expanded {
                Divider()
                details.padding(10)
                    .transition(.opacity)
            }
        }
        .nativeCard(padding: 0)
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }
        }
    }

    private var header: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: shown.symbol)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(shown.title).font(.callout.weight(.medium))
                if let summary = shown.summary {
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 6)
                stateView
                if let duration = shown.duration {
                    Text(ToolPresentation.durationText(duration))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.accessibilityLabel(expanded: expanded))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(expanded ? "Hides the input and result." : "Shows the input and result.")
    }

    @ViewBuilder private var stateView: some View {
        switch shown.state {
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Running").font(.caption).foregroundStyle(.secondary)
            }
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Label("Not completed", systemImage: "xmark.circle.fill")
                .font(.caption).foregroundStyle(.red)
        case .declined:
            Label("Declined", systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            let input = ToolPresentation.prettyInput(call.input)
            section("Input", text: input, lines: Self.inputLines)
            if let output = call.output {
                let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
                let clipped = !showsFullResult && lines.count > Self.resultLines
                section("Result", text: clipped ? lines.prefix(Self.resultLines).joined(separator: "\n") : output,
                        lines: nil, copyText: output)
                if clipped {
                    Button("Show all \(lines.count) lines") { showsFullResult = true }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func section(_ title: String, text: String, lines: Int?, copyText: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: copyText ?? text, label: "Copy \(title.lowercased())")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(lines)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

/// A small borderless Copy button that confirms with a checkmark for 1.2 s.
struct CopyButton: View {
    let text: String
    var label = "Copy"
    @State private var copied = false
    @Environment(\.claudeCopy) private var copyText

    var body: some View {
        Button {
            copyText(text)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(copied ? "Copied" : label)
    }
}
