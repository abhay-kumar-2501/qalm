import AppKit
import QalmCore
import SwiftUI

/// The plan card and the request sheet shown while the user is somewhere else. They are
/// "quiet" panels: shown with `orderFrontRegardless`, never made key and never activating qalm,
/// so a task that finishes planning while you type cannot swallow a keystroke. Click one (or open
/// the task panel with ⌃⌥P) to use the keyboard.
@MainActor final class AutopilotPanels {
    private(set) var taskPanel: FloatingPanel?
    private(set) var planPanel: FloatingPanel?
    private(set) var requestPanel: FloatingPanel?
    private(set) var firstRunPanel: FloatingPanel?
    private(set) var planTaskID: TaskID?
    private(set) var requestID: String?
    /// Tests: remember what would be shown, but build no window at all.
    var headless = false

    var taskPanelIsVisible: Bool { taskPanel?.isVisible == true }
    var taskPanelIsKey: Bool { taskPanel?.isKeyWindow == true }

    // MARK: Task panel (user-initiated: makes itself key)

    func showTaskPanel(model: TaskPanelModel, onExport: @escaping (TaskID) -> Void) {
        guard !headless else { return }
        let panel: FloatingPanel
        if let existing = taskPanel {
            panel = existing
        } else {
            panel = FloatingPanel(size: NSSize(width: 820, height: 560), resizable: true)
            panel.closesOnResignKey = false
            panel.minSize = NSSize(width: 640, height: 420)
            panel.setContent(TaskPanelView(model: model, onExport: onExport, onClose: { [weak panel] in panel?.dismiss() }))
            taskPanel = panel
            panel.position(.centeredOnMouseScreen)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func toggleTaskPanel(model: TaskPanelModel, onExport: @escaping (TaskID) -> Void) {
        if taskPanelIsVisible, taskPanelIsKey { taskPanel?.dismiss() } else { showTaskPanel(model: model, onExport: onExport) }
    }

    // MARK: Quiet panels

    private func quietPanel(size: NSSize) -> FloatingPanel {
        let panel = FloatingPanel(size: size, resizable: false)
        panel.closesOnResignKey = false
        panel.closesOnEscape = false
        return panel
    }

    /// Top right of the screen the pointer is on, a little below the menu bar.
    private func place(_ panel: FloatingPanel, stack: Int) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let gap = NativeMetrics.padding * 1.5
        var y = visible.maxY - gap - panel.frame.height
        if stack > 0 { y -= CGFloat(stack) * (panel.frame.height + gap) }
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - gap, y: max(visible.minY, y)))
    }

    func showPlanCard(model: TaskPanelModel, taskID: TaskID) {
        if headless { planTaskID = taskID; return }
        guard planTaskID != taskID || planPanel?.isVisible != true else { return }
        hidePlanCard()
        let panel = quietPanel(size: NSSize(width: 520, height: 520))
        panel.setContent(PlanCardHost(model: model, taskID: taskID))
        place(panel, stack: 0)
        panel.orderFrontRegardless()
        planPanel = panel
        planTaskID = taskID
    }

    func hidePlanCard() {
        planPanel?.close()
        planPanel?.setContent(nil as EmptyView?)
        planPanel = nil
        planTaskID = nil
    }

    func showRequest(model: TaskPanelModel, taskID: TaskID, requestID: String) {
        if headless { self.requestID = requestID; return }
        guard self.requestID != requestID || requestPanel?.isVisible != true else { return }
        hideRequest()
        let panel = quietPanel(size: NSSize(width: 480, height: 440))
        panel.setContent(RequestHost(model: model, taskID: taskID))
        place(panel, stack: planPanel == nil ? 0 : 1)
        panel.orderFrontRegardless()
        requestPanel = panel
        self.requestID = requestID
    }

    func hideRequest() {
        requestPanel?.close()
        requestPanel?.setContent(nil as EmptyView?)
        requestPanel = nil
        requestID = nil
    }

    // MARK: First run

    func showFirstRun(onContinue: @escaping () -> Void, onCancel: @escaping () -> Void) {
        guard !headless else { return }
        hideFirstRun()
        let panel = FloatingPanel(size: NSSize(width: 480, height: 400), resizable: false)
        panel.closesOnResignKey = false
        panel.closesOnEscape = false
        panel.setContent(FirstRunView(onContinue: { [weak self] in self?.hideFirstRun(); onContinue() },
                                      onCancel: { [weak self] in self?.hideFirstRun(); onCancel() }))
        panel.show(.centeredOnMouseScreen)
        firstRunPanel = panel
    }

    func hideFirstRun() {
        firstRunPanel?.close()
        firstRunPanel?.setContent(nil as EmptyView?)
        firstRunPanel = nil
    }

    func closeAll() {
        for panel in [taskPanel, planPanel, requestPanel, firstRunPanel] {
            panel?.close()
            panel?.setContent(nil as EmptyView?)
        }
        taskPanel = nil
        planPanel = nil
        requestPanel = nil
        firstRunPanel = nil
        planTaskID = nil
        requestID = nil
    }
}

/// The plan card in its own panel: follows the model, so it ends up empty when the plan is gone.
private struct PlanCardHost: View {
    let model: TaskPanelModel
    let taskID: TaskID

    var body: some View {
        NativePanel(title: "Plan", badge: PanelBadge("Needs you", state: .caution),
                    footer: PanelFooter(context: "Nothing runs until you start it",
                                        keyHints: [KeyHint(keys: ["↩"], action: "Start"), KeyHint(keys: ["Esc"], action: "Discard")])) {
            ScrollView {
                if let task = model.tasks.first(where: { $0.id == taskID }) {
                    PlanCardView(task: task,
                                 draft: Binding(get: { model.drafts[taskID] ?? task.instruction }, set: { model.drafts[taskID] = $0 }),
                                 onStart: { model.start(taskID) }, onRevise: { model.revise(taskID, instruction: $0) },
                                 onDiscard: { model.stop(taskID) },
                                 onSetAutonomy: { model.setAutonomy($0, for: taskID) })
                }
            }
        }
    }
}

/// A confirmation, question or hand-over in its own panel.
private struct RequestHost: View {
    let model: TaskPanelModel
    let taskID: TaskID

    var body: some View {
        NativePanel(title: "Background tasks", badge: PanelBadge("Needs you", state: .caution),
                    footer: PanelFooter(context: "The task waits for you")) {
            ScrollView {
                if let task = model.tasks.first(where: { $0.id == taskID }), let request = task.pending {
                    PendingRequestView(task: task, request: request,
                                       onResponse: { model.respond($0, to: taskID) }, onAnswer: { model.answer($0, for: taskID) })
                }
            }
        }
    }
}

/// "What leaves your Mac", shown before the first task (10A.5).
private struct FirstRunView: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NativePanel(title: "Background tasks", badge: PanelBadge("First run", state: .normal),
                    footer: PanelFooter(context: "You can change this in Settings")) {
            VStack(alignment: .leading, spacing: NativeMetrics.padding) {
                Text(AutopilotDisclosure.title).font(.headline)
                ForEach(AutopilotDisclosure.paragraphs, id: \.self) { paragraph in
                    Text(paragraph).font(.body).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button("Continue", action: onContinue).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("Not now", action: onCancel).buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                }
            }
            .padding(NativeMetrics.padding)
        }
    }
}
