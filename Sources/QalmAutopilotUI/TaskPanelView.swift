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

    var body: some View {
        let sections = model.sections
        NativePanel(title: "Autopilot", badge: badge(sections), captions: captions(sections),
                    footer: PanelFooter(context: "Local log · 30 days", keyHints: hints)) {
            HStack(spacing: 0) {
                TaskList(model: model, sections: sections)
                    .frame(width: 236)
                Divider()
                Group {
                    if let task = model.selected { TaskDetail(model: model, task: task) } else { EmptyDetail() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(shortcuts)
    }

    private var hints: [KeyHint] {
        [KeyHint(keys: ["⌘", "."], action: "Stop"), KeyHint(keys: ["Space"], action: "Pause"),
         KeyHint(keys: ["⌘", "E"], action: "Export"), KeyHint(keys: ["Esc"], action: "Close")]
    }

    private func badge(_ sections: TaskSections) -> PanelBadge {
        if !sections.waiting.isEmpty { return PanelBadge("Needs you", state: .caution) }
        if sections.running.contains(where: { $0.state == .running }) { return PanelBadge("Running", state: .normal) }
        return PanelBadge(sections.isEmpty ? "Idle" : "Standby", state: .normal)
    }

    private func captions(_ sections: TaskSections) -> [String] {
        ["\(sections.running.count) running", "\(sections.waiting.count) waiting", "\(sections.queued.count) queued"]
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
            if let task, task.state == .running || task.state == .paused, !model.isTyping {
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
        VStack(spacing: 8) {
            Text("No tasks yet").font(.title3).foregroundStyle(.secondary)
            Text("Open the command bar and type an instruction such as “move the screenshots on my Desktop into folders by month”, or start it with “do ”.")
                .font(.body).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(NativeMetrics.padding * 2)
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
                if sections.running.count + sections.waiting.count + sections.queued.count > 1 {
                    Button("Stop all") { model.stopAll() }.buttonStyle(.bordered).padding(.horizontal, 12).padding(.top, 8)
                }
                section("Running", sections.running)
                section("Waiting for you", sections.waiting)
                section("Queued", sections.queued)
                section("Finished", sections.finished)
            }
        }
        .accessibilityLabel("Tasks")
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [AutopilotTaskSnapshot]) -> some View {
        if !tasks.isEmpty {
            SectionCaption(text: "\(title) · \(tasks.count)").padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
            ForEach(tasks) { task in
                HStack(spacing: 2) {
                    Button { model.select(task.id) } label: { TaskRow(task: task) }.buttonStyle(.plain)
                    RowControls(model: model, task: task)
                }
                .nativeRow(selected: model.selectedID == task.id)
            }
        }
    }
}

private struct TaskRow: View {
    let task: AutopilotTaskSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(task.instruction).font(.body).lineLimit(2).multilineTextAlignment(.leading)
            HStack(spacing: 4) {
                GlyphTag(AutopilotText.stateWords(task), tint: Self.tint(task.state), glyph: Self.glyph(task.state))
                Spacer(minLength: 0)
                Text(([task.currentStep.flatMap { n in task.plan.map { "step \(n) of \($0.steps.count)" } }].compactMap { $0 }
                      + [AutopilotText.clock(task.elapsed), AutopilotText.cost(task.costUSD)]).joined(separator: " · "))
                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func tint(_ state: AutopilotTaskState) -> HUDTint {
        switch state {
        case .queued, .planning, .paused, .waiting: .muted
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

/// Pause or Resume, and Stop, on one row, so one task changes without touching the others.
private struct RowControls: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot

    var body: some View {
        if task.state == .running { icon("pause.fill", "Pause") { model.pause(task.id) } }
        if task.state == .paused { icon("play.fill", "Resume") { model.resume(task.id) } }
        if !task.state.isFinished { icon("stop.fill", "Stop") { model.stop(task.id) } }
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(.borderless).help(title).accessibilityLabel(title)
    }
}

/// The selected task's one-line steer field (spec 4.6).
private struct SteerField: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Change course for this task…", text: $text)
            .textFieldStyle(.roundedBorder).focused($focused)
            .onChange(of: focused) { _, now in model.isTyping = now }
            .onDisappear { model.isTyping = false }
            .onSubmit {
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { return }
                model.steer(task.id, text: line)
                text = ""
            }
    }
}

// MARK: Detail

private struct TaskDetail: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeMetrics.padding) {
                Header(task: task, receivedAt: model.receivedAt)
                Controls(model: model, task: task)
                if task.state == .running || task.state == .paused || AutopilotIslandContent.isHeld(task) { SteerField(model: model, task: task).id(task.id) }
                if task.state == .awaitingStart {
                    PlanCardView(task: task, draft: draftBinding, onStart: { model.start(task.id) },
                                 onRevise: { model.revise(task.id, instruction: $0) }, onDiscard: { model.stop(task.id) },
                                 onSetAutonomy: { model.setAutonomy($0, for: task.id) })
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                } else if let plan = task.plan {
                    PlanProgress(plan: plan, current: task.currentStep, finished: task.state.isFinished)
                }
                if let pending = task.pending {
                    PendingRequestView(task: task, request: pending,
                                       onResponse: { model.respond($0, to: task.id) }, onAnswer: { model.answer($0, for: task.id) })
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                }
                if task.state.isFinished { ResultCard(task: task) }
                StepLog(location: model.location, taskID: task.id, entries: model.entries)
            }
            .padding(NativeMetrics.padding)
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
            Text(task.instruction).font(.body).textSelection(.enabled)
            HStack(spacing: 4) {
                GlyphTag(AutopilotText.stateWords(task), tint: TaskRow.tint(task.state), glyph: TaskRow.glyph(task.state))
                if let tier = task.tier { TagLabel(tier.tagTitle, tint: tier.tint) }
                if let app = task.app { TagLabel(appTitle.isEmpty ? app : appTitle) }
                Spacer(minLength: 0)
            }
            if let activity = task.currentActivity, !task.state.isFinished {
                Text(activity).font(.body).foregroundStyle(.secondary)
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
            Text(label).font(.caption).foregroundStyle(.tertiary)
            Text(value).font(.body.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Controls: View {
    let model: TaskPanelModel
    let task: AutopilotTaskSnapshot

    var body: some View {
        HStack(spacing: 8) {
            switch task.state {
            case .running:
                Button("Pause") { model.pause(task.id) }.buttonStyle(.bordered)
                Button("Stop") { model.stop(task.id) }.buttonStyle(.bordered)
            case .paused:
                Button("Resume") { model.resume(task.id) }.buttonStyle(.borderedProminent)
                Button("Stop") { model.stop(task.id) }.buttonStyle(.bordered)
            case .planning, .queued, .awaitingUser, .waiting:
                Button("Stop") { model.stop(task.id) }.buttonStyle(.bordered)
            case .done:
                // An interrupted task picks up at its first unverified step (PRD 4.9).
                if task.canResume {
                    Button("Resume") { model.resumeInterrupted(task.id) }
                        .buttonStyle(.borderedProminent)
                        .help("Continue from the first step that is not verified")
                }
            case .awaitingStart:
                EmptyView()
            }
            if task.canUndo {
                Button("Undo") { model.undo(task.id) }.buttonStyle(.bordered)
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
            SectionCaption(text: "Plan")
            ForEach(plan.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(mark(step)).font(.body).foregroundStyle(color(step)).frame(width: 14)
                    Text(step.title).font(.body).foregroundStyle(step.id == current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    TagLabel(step.tier.tagTitle, tint: step.tier.tint)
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
        guard let current else { return Color.secondary.opacity(0.6) }
        return step.id == current ? Color.accentColor : Color.secondary.opacity(0.6)
    }
}

private struct ResultCard: View {
    let task: AutopilotTaskSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionCaption(text: "Result")
            if let summary = task.summary {
                Text(summary).font(.body).textSelection(.enabled)
            }
            ForEach(task.resultLinks, id: \.self) { link in
                Button { open(link) } label: { Text(link.hasPrefix("/") ? AutopilotText.shortPath(URL(fileURLWithPath: link)) : link).textCase(nil).lineLimit(1) }
                    .buttonStyle(.bordered)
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
            SectionCaption(text: "Step log · \(entries.count)")
            if entries.isEmpty {
                Text("Nothing logged yet.").font(.body).foregroundStyle(.tertiary)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch entry.kind {
            case .step: stepBody
            case .confirmation: confirmationBody
            default:
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    GlyphTag(Self.kindTitle(entry.kind.rawValue), tint: entry.isError ? .warning : .muted, glyph: entry.isError ? "✕" : nil)
                    Text([entry.intent, entry.result.isEmpty ? nil : entry.result].compactMap { $0 }.joined(separator: ": "))
                        .font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var stepBody: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let step = entry.step { Text("\(step)").font(.body.monospacedDigit()).foregroundStyle(.tertiary) }
                Text(entry.intent ?? entry.tool ?? "Step").font(.body)
                Spacer(minLength: 0)
                if let tier = entry.tier { TagLabel(tier.tagTitle, tint: tier.tint) }
            }
            if let tool = entry.tool { line("Tool", tool) }
            if !entry.arguments.isEmpty { line("Did", entry.arguments) }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if entry.isError { Text("✕").foregroundStyle(MetricState.warning.color).accessibilityLabel("Error") }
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
                GlyphTag("Confirmation", tint: .caution, glyph: "▲")
                if entry.tainted { TagLabel("Read untrusted content", tint: .caution) }
                Spacer(minLength: 0)
                if let answer = entry.answer { TagLabel("You: \(answer)", tint: answer.lowercased().hasPrefix("decline") ? .muted : .normal) }
            }
            if let prompt = entry.prompt { Text(prompt).font(.body).textSelection(.enabled) }
            ForEach(Array(entry.details.enumerated()), id: \.offset) { _, detail in
                Text(detail).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForEach(entry.screenshots, id: \.self) { path in ThumbnailView(url: location.screenshotURL(path, for: taskID)) }
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        LabeledLine(label: label, value: value, labelWidth: 44)
    }

    /// The log's kind in sentence case ("tool" becomes "Tool").
    private static func kindTitle(_ raw: String) -> String { raw.prefix(1).uppercased() + raw.dropFirst() }

    private func footer(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.tertiary)
            Text(value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// A screenshot from the log, decoded small and off the main thread.
private struct ThumbnailView: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: 120, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
        .task(id: url) {
            guard let url else { return }
            image = await Task.detached(priority: .utility) { Thumbnailer.thumbnail(at: url) }.value
        }
        .accessibilityLabel("Screenshot")
    }
}
