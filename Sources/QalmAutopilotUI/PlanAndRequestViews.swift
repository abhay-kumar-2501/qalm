import AppKit
import QalmCore
import SwiftUI

// The plan card and the confirmation, question and hand-over sheet (10A.2, 10A.5). System fonts
// and controls only; every state is spelled in words, so colour is never the only signal.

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
        case .web: .accent
        case .isolated: .muted
        }
    }

    /// The tier as a tag: "API", "AX", "Vision".
    var tagTitle: String { self == .vision ? "Vision" : chip }
}

/// A tag with an optional glyph in front, so a warning is never colour alone.
struct GlyphTag: View {
    let text: String
    var tint: HUDTint = .primary
    var glyph: String?

    init(_ text: String, tint: HUDTint = .primary, glyph: String? = nil) {
        self.text = text
        self.tint = tint
        self.glyph = glyph
    }

    var body: some View { TagLabel(glyph.map { "\($0) \(text)" } ?? text, tint: tint) }
}

/// The text of a section caption.
struct SectionCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

/// A small label beside a value, as the plan scope and the log rows use.
struct LabeledLine: View {
    let label: String
    let value: String
    var labelWidth: CGFloat = 56

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.tertiary).frame(width: labelWidth, alignment: .leading)
            Text(value).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
    /// Sets this task's autonomy level while the plan awaits start (PRD 8.1).
    var onSetAutonomy: (AutonomyLevel) -> Void = { _ in }
    @FocusState private var editing: Bool

    private var edited: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != task.instruction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionCaption(text: "Instruction (edit to change the plan)")
            TextField("Instruction", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .focused($editing)
                .onSubmit { edited ? onRevise(draft) : onStart() }
                .accessibilityLabel("Task instruction")

            if let plan = task.plan {
                SectionCaption(text: "Plan, \(plan.steps.count) \(plan.steps.count == 1 ? "step" : "steps")")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(plan.steps) { step in
                        PlanStepRow(step: step)
                        if step.id != plan.steps.last?.id { Divider() }
                    }
                }
                .background(.quaternary.opacity(0.6),
                            in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                ScopeSummary(scope: plan.scope)
            } else {
                Text("Planning…").font(.body).foregroundStyle(.secondary)
            }

            if task.plan != nil, task.state == .awaitingStart {
                AutonomyLevelPicker(level: task.autonomy ?? .confirmOutward, onChange: onSetAutonomy)
            }

            HStack(spacing: 8) {
                Button(edited ? "Re-plan" : "Start") { edited ? onRevise(draft) : onStart() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(task.plan == nil)
                Button("Discard", action: onDiscard)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if task.plan?.steps.contains(where: \.asksConfirmation) == true {
                    GlyphTag("Asks before some steps", tint: .caution, glyph: "▲")
                }
            }
        }
        .padding(NativeMetrics.padding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("A background task plan")
    }
}

/// The plan card's autonomy picker: shows the task's level and reports a change at once.
struct AutonomyLevelPicker: View {
    let level: AutonomyLevel
    let onChange: (AutonomyLevel) -> Void
    @State private var selection: AutonomyLevel

    init(level: AutonomyLevel, onChange: @escaping (AutonomyLevel) -> Void) {
        self.level = level
        self.onChange = onChange
        _selection = State(initialValue: level)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Autonomy", selection: $selection) {
                ForEach(AutonomyLevel.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityLabel("Autonomy level for this task")
            Text(selection.explanation).font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: selection) { _, new in if new != level { onChange(new) } }
        .onChange(of: level) { _, new in selection = new }
    }
}

struct PlanStepRow: View {
    let step: AutopilotPlanStep
    @State private var appTitle = ""

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(step.id)").font(.body.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 20, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(.body).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    TagLabel(step.tier.tagTitle, tint: step.tier.tint)
                    if let app = step.app { TagLabel(appTitle.isEmpty ? app : appTitle) }
                    GlyphTag(step.effect.title, tint: step.effect.tint, glyph: step.effect.glyph)
                    if step.asksConfirmation { GlyphTag("Asks", tint: .caution, glyph: "▲") }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, NativeMetrics.padding)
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
            SectionCaption(text: "Scope this approval fixes")
            LabeledLine(label: "Apps", value: appTitles.isEmpty ? "none" : appTitles.joined(separator: ", "))
            LabeledLine(label: "Folders", value: scope.folders.isEmpty ? "none" : scope.folders.map(AutopilotText.shortPath).joined(separator: ", "))
            LabeledLine(label: "Up to", value: scope.maxEffect.title)
        }
        .task(id: scope.apps) { appTitles = scope.apps.sorted().map { AutopilotText.appName($0) } }
        .accessibilityElement(children: .combine)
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
    @State private var alwaysAllow: AutonomyGrant?

    /// The grant "Always allow…" opens the sheet with; nil means the button is not shown.
    static func alwaysAllowGrant(for request: AutopilotPendingRequest) -> AutonomyGrant? {
        guard let grant = request.suggestedGrant, grant.actionClass.isGrantable else { return nil }
        return grant
    }

    /// Sends `.grant(edited)` only when the engine would accept it; otherwise returns why not
    /// and answers nothing, so the sheet stays open.
    static func answerGrant(_ edited: AutonomyGrant, for request: AutopilotPendingRequest,
                            onAnswer: (AutopilotAnswer) -> Void) -> String? {
        if let why = GrantForm.refusal(of: edited, expected: request.actionClass) { return why }
        onAnswer(.grant(edited))
        return nil
    }

    private var presentation: PendingPresentation { PendingPresentation.make(for: request) }

    var body: some View {
        let amber = request.reason == .confirmation || request.reason == .outOfScope || request.tainted
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                GlyphTag(presentation.title, tint: amber ? .caution : .accent, glyph: amber ? "▲" : nil)
                Text(AutopilotIslandContent.shortInstruction(task.instruction, limit: 60))
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Text(request.prompt).font(.body).fixedSize(horizontal: false, vertical: true)

            if request.tainted {
                Label("This task has read content from outside (files, mail or web pages). Check where these details came from.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(MetricState.caution.color)
                    .accessibilityLabel("Warning. This task has read untrusted content.")
            }

            if !request.details.isEmpty {
                SectionCaption(text: request.reason == .confirmation ? "Exactly what will happen" : "Details")
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(request.details.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.body)
                                .foregroundStyle(request.flaggedProvenance.contains { line.contains($0) } ? AnyShapeStyle(MetricState.caution.color) : AnyShapeStyle(.primary))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 180)
                .background(.quaternary.opacity(0.6),
                            in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                .accessibilityLabel("Details of the action")
            }

            if !request.flaggedProvenance.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionCaption(text: "Came from outside your instruction")
                    ForEach(request.flaggedProvenance, id: \.self) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("▲").accessibilityHidden(true)
                            Text(item).textSelection(.enabled)
                        }
                        .font(.body).foregroundStyle(MetricState.caution.color)
                    }
                }
            }

            if let data = request.screenshot, let image = Thumbnailer.image(from: data, maxPixel: 720) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit().frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
                    .accessibilityLabel("Window crop with the element outlined")
            }

            if !presentation.choices.isEmpty {
                SectionCaption(text: "Choose one")
                FlowButtons(titles: presentation.choices) { onAnswer(.choice($0)) }
            }

            if presentation.allowsText {
                TextField("Type an answer", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { send() }
                    .accessibilityLabel("Your answer")
            }

            HStack(spacing: 8) {
                if presentation.allowsText {
                    Button(presentation.primaryLabel) { send() }
                        .buttonStyle(.borderedProminent).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    // Return never confirms an outward or irreversible step; ⌘Return does.
                    Button(presentation.primaryLabel) { onResponse(presentation.primaryResponse) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(presentation.returnConfirms ? .defaultAction : KeyboardShortcut(.return, modifiers: .command))
                }
                Button(presentation.secondaryLabel) { onResponse(presentation.secondaryResponse) }
                    .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                if let suggested = Self.alwaysAllowGrant(for: request) {
                    Button("Always allow…") { alwaysAllow = suggested }.buttonStyle(.bordered)
                }
                if request.reason == .question, !presentation.choices.isEmpty || presentation.allowsText {
                    Spacer()
                    Button("Stop task") { onResponse(.stopTask) }.buttonStyle(.bordered)
                }
            }
        }
        .padding(NativeMetrics.padding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("A background task needs you: \(request.prompt)")
        .sheet(item: $alwaysAllow) { grant in
            GrantSheet(grant: grant, title: "Always allow", expectedClass: request.actionClass, onSave: { edited in
                if let why = Self.answerGrant(edited, for: request, onAnswer: onAnswer) { return why }
                alwaysAllow = nil
                return nil
            }, onCancel: { alwaysAllow = nil })
        }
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
                    .buttonStyle(.bordered)
            }
        }
    }
}
