import AppKit
import Observation
import QalmCore
import SwiftUI

/// State of one script run shown in the output panel.
@MainActor @Observable final class ScriptRunModel {
    var entry: ScriptEntry
    let arguments: [String]
    private(set) var output = ""
    private(set) var result: ScriptRunResult?
    private(set) var isRunning = false
    private(set) var message: String?
    private(set) var startedAt: Date?

    @ObservationIgnored var task: Task<ScriptRunResult, Never>?
    @ObservationIgnored var onCopy: () -> Void = {}
    @ObservationIgnored var onRerun: () -> Void = {}
    @ObservationIgnored var onStop: () -> Void = {}

    init(entry: ScriptEntry, arguments: [String]) {
        self.entry = entry
        self.arguments = arguments
    }

    func begin() {
        output = ""
        result = nil
        message = nil
        isRunning = true
        startedAt = Date()
    }

    func finish(_ result: ScriptRunResult) {
        self.result = result
        output = result.output
        isRunning = false
        task = nil
    }

    func fail(_ message: String) {
        self.message = message
        isRunning = false
    }

    /// "EXIT 0 · 1.24 S", with "· TRUNCATED AT 1 MB" when output was dropped.
    var statusCaption: String {
        guard let result else { return isRunning ? "Running" : (message ?? "") }
        var parts = [result.statusText, String(format: "%.2f s", result.duration)]
        if result.truncated { parts.append("output truncated at 1 MB") }
        return parts.joined(separator: " · ")
    }
}

/// One floating HUD panel per run, reused for re-runs.
@MainActor final class ScriptOutputPanels: ScriptOutputPresenting {
    private var panels: [ObjectIdentifier: FloatingPanel] = [:]
    private let hud: HUDEnvironment

    init(hud: HUDEnvironment) { self.hud = hud }

    func show(_ model: ScriptRunModel) {
        let panel = FloatingPanel(size: NSSize(width: 560, height: 380), resizable: true)
        panel.closesOnResignKey = false
        let key = ObjectIdentifier(model)
        panel.onClose = { [weak self, weak panel] in
            model.onStop()
            panel?.setContent(Optional<EmptyView>.none)
            self?.panels[key] = nil
        }
        panel.setContent(ScriptOutputView(model: model, close: { [weak panel] in panel?.close() })
            .hudEnvironment(hud))
        panels[key] = panel
        panel.show(.centeredOnMouseScreen)
    }

    func closeAll() {
        for panel in panels.values { panel.close() }
        panels = [:]
    }
}

/// The output panel: header with the script and its state, the output, and Copy, Re-run, Stop.
struct ScriptOutputView: View {
    let model: ScriptRunModel
    let close: () -> Void
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        HUDPanel(title: "Script", stateChip: stateChip, captions: [model.entry.title],
                 status: HUDStatusLine(context: model.statusCaption,
                                       keyHints: [HUDKeyHint(keys: ["esc"], action: "Close")]),
                 showsGrid: false) {
            VStack(alignment: .leading, spacing: HUDMetrics.grid) {
                Text((model.entry.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(HUDFont.micro)
                    .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ScrollView {
                    Text(outputText)
                        .font(HUDFont.prose.monospaced())
                        .foregroundStyle(model.output.isEmpty ? HUDColor.textTertiary : HUDColor.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(HUDMetrics.grid)
                }
                .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.divider(rendering.accessibility), lineWidth: HUDMetrics.hairline))
                HStack(spacing: HUDMetrics.grid) {
                    Button("Copy") { model.onCopy() }
                        .buttonStyle(.hudSecondary)
                        .disabled(model.output.isEmpty)
                    Button("Re-run") { model.onRerun() }
                        .buttonStyle(.hudSecondary)
                        .disabled(model.isRunning)
                    Button("Stop") { model.onStop() }
                        .buttonStyle(.hudPrimary)
                        .disabled(!model.isRunning)
                    Spacer()
                    Button("Close") { close() }
                        .buttonStyle(.hudSecondary)
                }
            }
            .padding(HUDMetrics.cardPadding)
        }
    }

    private var outputText: String {
        if let message = model.message { return message }
        if model.output.isEmpty { return model.isRunning ? "Running…" : "No output." }
        return model.output
    }

    private var stateChip: HUDStateChip? {
        if model.isRunning { return HUDStateChip("RUN") }
        guard let result = model.result else { return nil }
        return result.succeeded ? HUDStateChip("OK") : HUDStateChip("FAIL", state: .warning)
    }
}
