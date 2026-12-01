import AppKit
import QalmCore
import SwiftUI

// The plan card and the confirmation, question and hand-over sheet (10A.2, 10A.5). HUD tokens
// and components only; every state is spelled in words, so colour is never the only signal.

extension ToolEffect {
    /// Plain words for the plan card and the log.
    var title: String {
        switch self {
        case .read: "Read only"
        case .localReversible: "Local, undoable"
        case .destructive: "Destructive"
        case .outward: "Outward"
        case .settings: "Settings"
        case .blocked: "Blocked"
        }
    }

    var tint: HUDTint {
        switch self {
        case .read: .muted
        case .localReversible: .normal
        case .destructive, .settings: .caution
        case .outward, .blocked: .warning
        }
    }

    var glyph: String? {
        switch self {
        case .destructive, .settings: "▲"
        case .outward, .blocked: "✕"
        default: nil
        }
    }
}

extension AutopilotTier {
    var tint: HUDTint {
        switch self {
        case .directAPI: .normal
        case .accessibility: .accent
        case .vision: .caution
        }
    }
}

/// The text of a section caption.
struct HUDCaption: View {
    let text: String
    var body: some View {
        Text(HUDFormat.label(text))
            .font(HUDFont.label)
            .tracking(HUDFont.labelTracking)
            .foregroundStyle(HUDColor.textTertiary)
    }
}

// MARK: Plan card

/// The plan the model proposed (10A.2): numbered steps, the apps and folders it touches, the tier
/// of each step and which steps will ask. Return starts, Esc discards, the text is editable.
struct PlanCardView: View {
    let task: AutopilotTaskSnapshot
    @Binding var draft: String
    let onStart: () -> Void
    let onRevise: (String) -> Void
    let onDiscard: () -> Void
    @Environment(\.hudRendering) private var rendering
    @FocusState private var editing: Bool

    private var edited: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != task.instruction
    }

    var body: some View {
        let a11y = rendering.accessibility
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            HUDCaption(text: "Instruction (edit to change the plan)")
            TextField("Instruction", text: $draft, axis: .vertical)
                .textFieldStyle(.hud)
                .lineLimit(1...3)
                .focused($editing)
                .onSubmit { edited ? onRevise(draft) : onStart() }
                .accessibilityLabel("Task instruction")

            if let plan = task.plan {
                HUDCaption(text: "Plan, \(plan.steps.count) \(plan.steps.count == 1 ? "step" : "steps")")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(plan.steps) { step in
                        PlanStepRow(step: step)
                        if step.id != plan.steps.last?.id {
                            Rectangle().fill(HUDColor.divider(a11y)).frame(height: HUDMetrics.hairline)
                        }
                    }
                }
                .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                ScopeSummary(scope: plan.scope)
            } else {
                Text("Planning…").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
            }

            HStack(spacing: HUDMetrics.grid) {
                Button(edited ? "Re-plan" : "Start") { edited ? onRevise(draft) : onStart() }
                    .buttonStyle(.hudPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(task.plan == nil)
                Button("Discard", action: onDiscard)
                    .buttonStyle(.hudSecondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if task.plan?.steps.contains(where: \.asksConfirmation) == true {
                    HUDChip("Asks before some steps", tint: .caution, glyph: "▲")
                }
            }
        }
        .padding(HUDMetrics.cardPadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Autopilot plan")
    }
}

struct PlanStepRow: View {
    let step: AutopilotPlanStep
    @State private var appTitle = ""

    var body: some View {
        HStack(alignment: .top, spacing: HUDMetrics.grid) {
            Text("\(step.id)").font(HUDFont.value).foregroundStyle(HUDColor.textTertiary).frame(width: 20, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    HUDChip(step.tier.chip, tint: step.tier.tint)
                    if let app = step.app { HUDChip(appTitle.isEmpty ? app : appTitle, tint: .primary) }
                    HUDChip(step.effect.title, tint: step.effect.tint, glyph: step.effect.glyph)
                    if step.asksConfirmation { HUDChip("Asks", tint: .caution, glyph: "▲") }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .padding(.vertical, 6)
        .task { if let app = step.app { appTitle = AutopilotText.appName(app) } }
        .accessibilityElement(children: .combine)
    }
}

/// The apps, the folders and the highest effect class approving the plan fixes (10A.5 scope lock).
struct ScopeSummary: View {
    let scope: AutopilotScope
    @State private var appTitles: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HUDCaption(text: "Scope this approval fixes")
            line("Apps", appTitles.isEmpty ? "none" : appTitles.joined(separator: ", "))
            line("Folders", scope.folders.isEmpty ? "none" : scope.folders.map(AutopilotText.shortPath).joined(separator: ", "))
            line("Up to", scope.maxEffect.title)
        }
        .task(id: scope.apps) { appTitles = scope.apps.sorted().map { AutopilotText.appName($0) } }
        .accessibilityElement(children: .combine)
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HUDMetrics.grid) {
            Text(HUDFormat.label(label)).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary).frame(width: 56, alignment: .leading)
            Text(value).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Confirmation, question and hand-over

/// One request the task is waiting on. Shows the exact content of an outward or irreversible
/// step: nothing is summarised away, and items that came from untrusted content stand out.
struct PendingRequestView: View {
    let task: AutopilotTaskSnapshot
    let request: AutopilotPendingRequest
    let onResponse: (PendingPresentation.Response) -> Void
    let onAnswer: (AutopilotAnswer) -> Void
    @State private var typed = ""
    @Environment(\.hudRendering) private var rendering

    private var presentation: PendingPresentation { PendingPresentation.make(for: request) }

    var body: some View {
        let a11y = rendering.accessibility
        let amber = request.reason == .confirmation || request.reason == .outOfScope || request.tainted
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            HStack(spacing: HUDMetrics.grid) {
                HUDChip(presentation.title, tint: amber ? .caution : .accent, glyph: amber ? "▲" : nil)
                Text(AutopilotIslandContent.shortInstruction(task.instruction, limit: 60))
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary).lineLimit(1)
            }
            Text(request.prompt).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary).fixedSize(horizontal: false, vertical: true)

            if request.tainted {
                Label("This task has read content from outside (files, mail or web pages). Check where these details came from.",
                      systemImage: "exclamationmark.triangle")
                    .font(HUDFont.micro).foregroundStyle(HUDColor.caution)
                    .accessibilityLabel("Warning. This task has read untrusted content.")
            }

            if !request.details.isEmpty {
                HUDCaption(text: request.reason == .confirmation ? "Exactly what will happen" : "Details")
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(request.details.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(HUDFont.body)
                                .foregroundStyle(request.flaggedProvenance.contains { line.contains($0) } ? HUDColor.caution : HUDColor.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(HUDMetrics.grid)
                }
                .frame(maxHeight: 180)
                .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                .accessibilityLabel("Details of the action")
            }

            if !request.flaggedProvenance.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    HUDCaption(text: "Came from outside your instruction")
                    ForEach(request.flaggedProvenance, id: \.self) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("▲").accessibilityHidden(true)
                            Text(item).textSelection(.enabled)
                        }
                        .font(HUDFont.body).foregroundStyle(HUDColor.caution)
                    }
                }
            }

            if let data = request.screenshot, let image = Thumbnailer.image(from: data, maxPixel: 720) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit().frame(maxHeight: 200)
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous).strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                    .accessibilityLabel("Window crop with the element outlined")
            }

            if !presentation.choices.isEmpty {
                HUDCaption(text: "Choose one")
                FlowButtons(titles: presentation.choices) { onAnswer(.choice($0)) }
            }

            if presentation.allowsText {
                TextField("Type an answer", text: $typed)
                    .textFieldStyle(.hud)
                    .onSubmit { send() }
                    .accessibilityLabel("Your answer")
            }

            HStack(spacing: HUDMetrics.grid) {
                if presentation.allowsText {
                    Button(presentation.primaryLabel) { send() }
                        .buttonStyle(.hudPrimary).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    // Return never confirms an outward or irreversible step; ⌘Return does.
                    Button(presentation.primaryLabel) { onResponse(presentation.primaryResponse) }
                        .buttonStyle(.hudPrimary)
                        .keyboardShortcut(presentation.returnConfirms ? .defaultAction : KeyboardShortcut(.return, modifiers: .command))
                }
                Button(presentation.secondaryLabel) { onResponse(presentation.secondaryResponse) }
                    .buttonStyle(.hudSecondary).keyboardShortcut(.cancelAction)
                if request.reason == .question, !presentation.choices.isEmpty || presentation.allowsText {
                    Spacer()
                    Button("Stop task") { onResponse(.stopTask) }.buttonStyle(.hudSecondary)
                }
            }
        }
        .padding(HUDMetrics.cardPadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Autopilot needs you: \(request.prompt)")
    }

    private func send() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onAnswer(.text(text))
        typed = ""
    }
}

/// Candidates as a wrapping row of buttons.
struct FlowButtons: View {
    let titles: [String]
    let action: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(titles, id: \.self) { title in
                Button { action(title) } label: { Text(title).textCase(nil).lineLimit(2).multilineTextAlignment(.leading) }
                    .buttonStyle(.hudSecondary)
            }
        }
    }
}
