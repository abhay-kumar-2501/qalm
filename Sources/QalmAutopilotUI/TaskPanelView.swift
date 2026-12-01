import AppKit
import QalmCore
import SwiftUI

/// The task panel (⌃⌥P, 10A.2): Running, Queued and Finished tasks on the left; on the right the
/// selected task's plan card or request, controls, result and step log. `⌘.` stops the running
/// task, Space pauses, `⌘E` exports the log.
struct TaskPanelView: View {
    let model: TaskPanelModel
    let onExport: (TaskID) -> Void
    let onClose: () -> Void
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let sections = model.sections
        HUDPanel(title: "Autopilot", stateChip: stateChip(sections), captions: captions(sections),
                 status: HUDStatusLine(context: "LOCAL LOG · 30 DAYS", keyHints: hints), showsGrid: rendering.showsGrid) {
            HStack(spacing: 0) {
                TaskList(model: model, sections: sections)
                    .frame(width: 236)
                Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(width: HUDMetrics.hairline)
                Group {
                    if let task = model.selected { TaskDetail(model: model, task: task) } else { EmptyDetail() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(shortcuts)
    }

    private var hints: [HUDKeyHint] {
        [HUDKeyHint(keys: ["⌘", "."], action: "Stop"), HUDKeyHint(keys: ["Space"], action: "Pause"),
         HUDKeyHint(keys: ["⌘", "E"], action: "Export"), HUDKeyHint(keys: ["Esc"], action: "Close")]
    }

    private func stateChip(_ sections: TaskSections) -> HUDStateChip {
        if sections.running.contains(where: { if case .awaitingUser = $0.state { true } else { false } }) { return HUDStateChip("Needs you", state: .caution) }
        if sections.running.contains(where: { $0.state == .running }) { return HUDStateChip("Running", state: .normal) }
        return HUDStateChip(sections.isEmpty ? "Idle" : "Standby", state: .normal)
    }

    private func captions(_ sections: TaskSections) -> [String] {
        ["\(sections.running.count) running", "\(sections.queued.count) queued"]
    }

    /// Keyboard shortcuts, as hidden buttons so they work wherever focus is inside the panel.
    @ViewBuilder private var shortcuts: some View {
        let task = model.target
        ZStack {
            Button("Stop") { if let id = runningTarget(task)?.id { model.stop(id) } }
                .keyboardShortcut(".", modifiers: .command)
            Button("Export") { if let id = model.selected?.id ?? task?.id { onExport(id) } }
                .keyboardShortcut("e", modifiers: .command)
            // Space pauses only while a task is running or paused: with a text field on screen
            // (plan card, question) it must stay a space.
            if let task, task.state == .running || task.state == .paused {
                Button("Pause") { model.togglePause(task.id) }.keyboardShortcut(.space, modifiers: [])
            }
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private func runningTarget(_ task: AutopilotTaskSnapshot?) -> AutopilotTaskSnapshot? {
        if let task, !task.state.isFinished { return task }
        return model.sections.running.first
    }
}

private struct EmptyDetail: View {
    var body: some View {
        VStack(spacing: HUDMetrics.grid) {
            Text("No tasks yet").font(HUDFont.value).foregroundStyle(HUDColor.textSecondary)
            Text("Open the command bar and type an instruction such as “move the screenshots on my Desktop into folders by month”, or start it with “do ”.")
                .font(HUDFont.prose).foregroundStyle(HUDColor.textTertiary).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(HUDMetrics.cardPadding * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: List

private struct TaskList: View {
    let model: TaskPanelModel
    let sections: TaskSections

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                section("Running", sections.running)
                section("Queued", sections.queued)
                section("Finished", sections.finished)
            }
        }
        .accessibilityLabel("Tasks")
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [AutopilotTaskSnapshot]) -> some View {
        if !tasks.isEmpty {
            HUDCaption(text: "\(title) · \(tasks.count)").padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
            ForEach(tasks) { task in
                Button { model.select(task.id) } label: { TaskRow(task: task) }
                    .buttonStyle(.plain)
                    .hudListRow(selected: model.selectedID == task.id)
            }
        }
    }
}

private struct TaskRow: View {
    let task: AutopilotTaskSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(task.instruction).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).lineLimit(2).multilineTextAlignment(.leading)
            HStack(spacing: 4) {
                HUDChip(AutopilotText.stateTitle(task.state), tint: Self.tint(task.state), glyph: Self.glyph(task.state))
                Spacer(minLength: 0)
                Text("\(AutopilotText.clock(task.elapsed)) · \(AutopilotText.cost(task.costUSD))")
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func tint(_ state: AutopilotTaskState) -> HUDTint {
        switch state {
        case .queued, .planning, .paused: .muted
        case .awaitingStart, .awaitingUser: .caution
        case .running: .accent
        case .done(let outcome): outcome == .succeeded ? .normal : (outcome == .failed ? .warning : .caution)
        }
    }

    static func glyph(_ state: AutopilotTaskState) -> String? {
        switch state {
        case .awaitingStart, .awaitingUser: "▲"
        case .done(.failed): "✕"
        default: nil
        }
    }
}

// MARK: Detail

private struct TaskDetail: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HUDMetrics.cardPadding) {
                Header(task: task, receivedAt: model.receivedAt)
                Controls(model: model, task: task)
                if task.state == .awaitingStart {
                    PlanCardView(task: task, draft: draftBinding, onStart: { model.start(task.id) },
                                 onRevise: { model.revise(task.id, instruction: $0) }, onDiscard: { model.stop(task.id) })
                        .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                } else if let plan = task.plan {
                    PlanProgress(plan: plan, current: task.currentStep, finished: task.state.isFinished)
                }
                if let pending = task.pending {
                    PendingRequestView(task: task, request: pending,
                                       onResponse: { model.respond($0, to: task.id) }, onAnswer: { model.answer($0, for: task.id) })
                        .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                }
                if task.state.isFinished { ResultCard(task: task) }
                StepLog(location: model.location, taskID: task.id, entries: model.entries)
            }
            .padding(HUDMetrics.cardPadding)
        }
    }

    private var draftBinding: Binding<String> {
        Binding(get: { model.drafts[task.id] ?? task.instruction }, set: { model.drafts[task.id] = $0 })
    }
}

private struct Header: View {
    let task: AutopilotTaskSnapshot
    let receivedAt: Date
    @State private var appTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.instruction).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).textSelection(.enabled)
            HStack(spacing: 4) {
                HUDChip(AutopilotText.stateTitle(task.state), tint: TaskRow.tint(task.state), glyph: TaskRow.glyph(task.state))
                if let tier = task.tier { HUDChip(tier.chip, tint: tier.tint) }
                if let app = task.app { HUDChip(appTitle.isEmpty ? app : appTitle, tint: .primary) }
                Spacer(minLength: 0)
            }
            if let activity = task.currentActivity, !task.state.isFinished {
                Text(activity).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
            }
            Telemetry(task: task, receivedAt: receivedAt)
        }
        .task(id: task.app) { appTitle = task.app.map { AutopilotText.appName($0) } ?? "" }
        .accessibilityElement(children: .contain)
    }
}

/// Elapsed time, cost and tokens. The clock ticks once a second while the panel is on screen and
/// the task is running; nothing ticks otherwise (section 12: no timer without a window).
private struct Telemetry: View {
    let task: AutopilotTaskSnapshot
    let receivedAt: Date

    var body: some View {
        HStack(spacing: 12) {
            if task.state == .running {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    item("Elapsed", AutopilotText.clock(task.elapsed + max(0, context.date.timeIntervalSince(receivedAt))))
                }
            } else {
                item("Elapsed", AutopilotText.clock(task.elapsed))
            }
            item("Cost", AutopilotText.cost(task.costUSD))
            item("Rounds", "\(task.toolRounds)")
            item("Tokens", "\(task.usage.inputTokens) in · \(task.usage.outputTokens) out")
        }
    }

    private func item(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(HUDFormat.label(label)).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            Text(value).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Controls: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot

    var body: some View {
        HStack(spacing: HUDMetrics.grid) {
            switch task.state {
            case .running:
                Button("Pause") { model.pause(task.id) }.buttonStyle(.hudSecondary)
                Button("Stop") { model.stop(task.id) }.buttonStyle(.hudSecondary)
            case .paused:
                Button("Resume") { model.resume(task.id) }.buttonStyle(.hudPrimary)
                Button("Stop") { model.stop(task.id) }.buttonStyle(.hudSecondary)
            case .planning, .queued, .awaitingUser:
                Button("Stop") { model.stop(task.id) }.buttonStyle(.hudSecondary)
            case .awaitingStart, .done:
                EmptyView()
            }
            if task.canUndo {
                Button("Undo") { model.undo(task.id) }.buttonStyle(.hudSecondary)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct PlanProgress: View {
    let plan: AutopilotPlan
    let current: Int?
    let finished: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HUDCaption(text: "Plan")
            ForEach(plan.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(mark(step)).font(HUDFont.body).foregroundStyle(color(step)).frame(width: 14)
                    Text(step.title).font(HUDFont.body).foregroundStyle(step.id == current ? HUDColor.textPrimary : HUDColor.textSecondary)
                    HUDChip(step.tier.chip, tint: step.tier.tint)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step \(step.id): \(step.title)\(step.id == current ? ", current" : "")")
            }
        }
    }

    private func mark(_ step: AutopilotPlanStep) -> String {
        guard let current else { return finished ? "✓" : "·" }
        return step.id < current ? "✓" : (step.id == current ? "▸" : "·")
    }

    private func color(_ step: AutopilotPlanStep) -> Color {
        guard let current else { return HUDColor.textTertiary }
        return step.id == current ? HUDColor.accent : HUDColor.textTertiary
    }
}

private struct ResultCard: View {
    let task: AutopilotTaskSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HUDCaption(text: "Result")
            if let summary = task.summary {
                Text(summary).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).textSelection(.enabled)
            }
            ForEach(task.resultLinks, id: \.self) { link in
                Button { open(link) } label: { Text(link.hasPrefix("/") ? AutopilotText.shortPath(URL(fileURLWithPath: link)) : link).textCase(nil).lineLimit(1) }
                    .buttonStyle(.hudSecondary)
            }
        }
    }

    /// A click on a result: reveal a file in Finder, open a link.
    private func open(_ link: String) {
        if link.hasPrefix("/") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: link)]) }
        else if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

// MARK: Step log

private struct StepLog: View {
    let location: TaskLogLocation
    let taskID: TaskID
    let entries: [AutopilotStepLogEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HUDCaption(text: "Step log · \(entries.count)")
            if entries.isEmpty {
                Text("Nothing logged yet.").font(HUDFont.body).foregroundStyle(HUDColor.textTertiary)
            }
            ForEach(entries) { entry in LogRow(location: location, taskID: taskID, entry: entry) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step log")
    }
}

private struct LogRow: View {
    let location: TaskLogLocation
    let taskID: TaskID
    let entry: AutopilotStepLogEntry
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch entry.kind {
            case .step: stepBody
            case .confirmation: confirmationBody
            default:
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HUDChip(entry.kind.rawValue, tint: entry.isError ? .warning : .muted, glyph: entry.isError ? "✕" : nil)
                    Text([entry.intent, entry.result.isEmpty ? nil : entry.result].compactMap { $0 }.joined(separator: ": "))
                        .font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).textSelection(.enabled)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var stepBody: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let step = entry.step { Text("\(step)").font(HUDFont.value).foregroundStyle(HUDColor.textTertiary) }
                Text(entry.intent ?? entry.tool ?? "Step").font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary)
                Spacer(minLength: 0)
                if let tier = entry.tier { HUDChip(tier.chip, tint: tier.tint) }
            }
            if let tool = entry.tool { line("Tool", tool) }
            if !entry.arguments.isEmpty { line("Did", entry.arguments) }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if entry.isError { Text("✕").foregroundStyle(HUDColor.warning).accessibilityLabel("Error") }
                line("Result", entry.result)
            }
            HStack(spacing: 10) {
                if let ms = entry.durationMS { footer("Time", AutopilotText.duration(Double(ms) / 1000)) }
                if let input = entry.inputTokens, let output = entry.outputTokens { footer("Tokens", "\(input) in · \(output) out") }
                if let cost = entry.costUSD { footer("Cost", AutopilotText.cost(cost)) }
            }
            if !entry.screenshots.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(entry.screenshots, id: \.self) { path in
                            ThumbnailView(url: location.screenshotURL(path, for: taskID))
                        }
                    }
                }
            }
        }
    }

    private var confirmationBody: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                HUDChip("Confirmation", tint: .caution, glyph: "▲")
                if entry.tainted { HUDChip("Read untrusted content", tint: .caution) }
                Spacer(minLength: 0)
                if let answer = entry.answer { HUDChip("You: \(answer)", tint: answer.lowercased().hasPrefix("decline") ? .muted : .normal) }
            }
            if let prompt = entry.prompt { Text(prompt).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).textSelection(.enabled) }
            ForEach(Array(entry.details.enumerated()), id: \.offset) { _, detail in
                Text(detail).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).textSelection(.enabled)
            }
            ForEach(entry.screenshots, id: \.self) { path in ThumbnailView(url: location.screenshotURL(path, for: taskID)) }
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(HUDFormat.label(label)).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary).frame(width: 44, alignment: .leading)
            Text(value).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func footer(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(HUDFormat.label(label)).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            Text(value).font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
        }
    }
}

/// A screenshot from the log, decoded small and off the main thread.
private struct ThumbnailView: View {
    let url: URL?
    @State private var image: CGImage?
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Rectangle().fill(HUDColor.raised)
            }
        }
        .frame(width: 120, height: 76)
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusChip, style: .continuous)
            .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        .task(id: url) {
            guard let url else { return }
            image = await Task.detached(priority: .utility) { Thumbnailer.thumbnail(at: url) }.value
        }
        .accessibilityLabel("Screenshot")
    }
}
