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
    /// Stop was pressed and the process is being ended.
    private(set) var isStopping = false
    /// The panel was closed. A running script is not killed by that; it finishes in the background.
    var panelClosed = false {
        didSet { if panelClosed, !oldValue { onPanelClosed() } }
    }

    @ObservationIgnored var task: Task<ScriptRunResult, Never>?
    @ObservationIgnored var onCopy: () -> Void = {}
    @ObservationIgnored var onRerun: () -> Void = {}
    @ObservationIgnored var onStop: () -> Void = {}
    @ObservationIgnored var onPanelClosed: () -> Void = {}

    init(entry: ScriptEntry, arguments: [String]) {
        self.entry = entry
        self.arguments = arguments
    }

    func begin() {
        output = ""
        result = nil
        message = nil
        isRunning = true
        isStopping = false
        startedAt = Date()
    }

    /// Ends the running script (SIGTERM, then SIGKILL, for it and what it started).
    func stop() {
        guard isRunning, let task, !isStopping else { return }
        isStopping = true
        task.cancel()
    }

    func finish(_ result: ScriptRunResult) {
        self.result = result
        output = result.output
        isRunning = false
        isStopping = false
        task = nil
    }

    func fail(_ message: String) {
        self.message = message
        isRunning = false
    }

    /// "Exit 0 · 1.24 s", with "· output truncated at 1 MB" when output was dropped.
    var statusCaption: String {
        guard let result else { return isRunning ? (isStopping ? "Stopping…" : "Running…") : (message ?? "") }
        var parts = [result.statusText, String(format: "%.2f s", result.duration)]
        if result.truncated { parts.append("output truncated at 1 MB") }
        return parts.joined(separator: " · ")
    }
}

/// One floating panel per run, reused for re-runs.
@MainActor final class ScriptOutputPanels: ScriptOutputPresenting {
    private(set) var panels: [ObjectIdentifier: FloatingPanel] = [:]

    /// The environment parameter is kept for the feature's call site; native views need none.
    init(hud: HUDEnvironment) {}

    func show(_ model: ScriptRunModel) {
        show(model, makeKey: true)
    }

    private func show(_ model: ScriptRunModel, makeKey: Bool) {
        if let existing = panels[ObjectIdentifier(model)] {
            if makeKey { existing.makeKeyAndOrderFront(nil) } else { existing.orderFrontRegardless() }
            return
        }
        let panel = FloatingPanel(size: NSSize(width: 560, height: 380), resizable: true)
        panel.closesOnResignKey = false
        let key = ObjectIdentifier(model)
        panel.onClose = { [weak self, weak panel] in
            // Closing never kills a running script; it finishes in the background and the
            // result is posted when it ends (see ScriptsController.execute).
            model.panelClosed = true
            panel?.setContent(Optional<EmptyView>.none)
            self?.panels[key] = nil
        }
        panel.setContent(ScriptOutputView(model: model, close: { [weak panel] in panel?.dismiss() }))
        panels[key] = panel
        if makeKey {
            panel.show(.centeredOnMouseScreen)
        } else {
            panel.becomesKeyOnlyIfNeeded = true
            let mouse = NSEvent.mouseLocation
            if let visible = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.midY - panel.frame.height / 2))
            }
            panel.orderFrontRegardless()   // never key: focus stays where it was
        }
    }

    /// Shows the panel without making it key: the user's app (or the command bar) keeps focus.
    func showInBackground(_ model: ScriptRunModel) {
        show(model, makeKey: false)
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

    var body: some View {
        NativePanel(title: "Script", badge: badge, captions: [model.entry.title],
                    footer: PanelFooter(context: model.statusCaption,
                                        keyHints: [KeyHint(keys: ["⌘."], action: "Stop"), KeyHint(keys: ["⎋"], action: "Close")])) {
            VStack(alignment: .leading, spacing: 8) {
                Text((model.entry.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ScrollView {
                    Text(outputText)
                        .font(.body.monospaced())
                        .foregroundStyle(model.output.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                }
                .background(.quaternary.opacity(0.6),
                            in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                HStack(spacing: 8) {
                    Button("Copy") { model.onCopy() }
                        .buttonStyle(.bordered)
                        .disabled(model.output.isEmpty)
                    Button("Re-run") { model.onRerun() }
                        .buttonStyle(.bordered)
                        .disabled(model.isRunning)
                    if model.isRunning {
                        ProgressView().controlSize(.small)
                        Text(model.isStopping ? "Stopping…" : "Running…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Stop") { model.onStop() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(".", modifiers: .command)
                        .disabled(!model.isRunning || model.isStopping)
                    Spacer()
                    Button("Close") { close() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(NativeMetrics.padding)
        }
    }

    private var outputText: String {
        if let message = model.message { return message }
        if model.output.isEmpty { return model.isRunning ? (model.isStopping ? "Stopping…" : "Running…") : "No output." }
        return model.output
    }

    private var badge: PanelBadge? {
        if model.isRunning { return PanelBadge("Running") }
        guard let result = model.result else { return nil }
        return result.succeeded ? PanelBadge("OK") : PanelBadge("Failed", state: .warning)
    }
}
