import AppKit
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// Sentence case for the engine's status words ("NEEDS TRUST" becomes "Needs trust").
func sentenceCase(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst().lowercased()
}

/// Settings > Automations (10B.5): the list, the pause switch, the log, Import and Export.
struct AutomationsPane: View {
    let host: AutomationsHost

    var body: some View {
        if let engine = host.engine {
            AutomationsList(engine: engine)
        } else {
            Form {
                Section {
                    Text("Automations are switched off. Turn the feature on to write rules.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// What the editor sheet is editing, and the problems to show above it.
private struct EditorRequest: Identifiable {
    var rule: Rule
    var problems: [String] = []
    var id: String { rule.id }
}

private struct AutomationsList: View {
    let engine: AutomationEngine
    @State private var editor: EditorRequest?
    @State private var trustRuleID: String?
    @State private var showLog = false
    @State private var message: String?
    @State private var pendingDelete: Rule?

    var body: some View {
        Form {
            Section {
                controls
                if let error = engine.lastError ?? message {
                    Text(error)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text("Automations run only while qalm is running. Nothing is installed in macOS: no login scripts, no background agents.")
            }

            Section("Rules") {
                if engine.rules.isEmpty {
                    Text("No rules yet. Add one from a template or start a new rule.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(engine.rules) { rule in
                        RuleRow(engine: engine, rule: rule,
                                enabled: Binding(get: { rule.enabled }, set: { enable(rule, $0) }),
                                edit: { editor = EditorRequest(rule: rule) },
                                delete: { pendingDelete = rule })
                    }
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showLog) {
                    RunLogView(entries: engine.runLog, verbTitle: { engine.verb(for: $0)?.title ?? $0 })
                } label: {
                    Text("Run log · last \(RunLogEntry.capacity) runs")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(AutomationsPaneText.deleteTitle(pendingDelete), isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { rule in
            Button("Delete", role: .destructive) { engine.delete(rule.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This can't be undone.")
        }
        .sheet(item: $editor) { request in
            RuleEditor(engine: engine, rule: request.rule, problems: request.problems) { editor = nil }
        }
        .sheet(isPresented: Binding(get: { trustRuleID != nil }, set: { if !$0 { trustRuleID = nil } })) {
            if let id = trustRuleID, let rule = engine.rule(id) {
                TrustSheetView(engine: engine, rule: rule) { choice in
                    trustRuleID = nil
                    switch choice {
                    case .trust: handle(engine.trust(id), for: rule)
                    case .askEveryTime: handle(engine.chooseAskEveryTime(id), for: rule)
                    case .cancel: break
                    }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { engine.isPaused }, set: { engine.setPaused($0) })) {
                Text("Pause all rules")
            }
            if engine.isPaused { StatusBadge("Rules paused", state: .caution) }
            Spacer()
            Menu("Add") {
                Button("New rule") { editor = EditorRequest(rule: newRule()) }
                Divider()
                ForEach(RuleTemplates.all) { template in
                    Button(template.title) { editor = EditorRequest(rule: engine.addTemplate(template)) }
                }
            }
            .menuStyle(.button)
            .fixedSize()
            Button("Import") { importRules() }
            Button("Export") { exportRules() }
        }
    }

    private func newRule() -> Rule {
        let kind = engine.availableTriggers().first
        return Rule(name: "New rule", trigger: Trigger(type: kind?.id ?? "power.pluggedIn"))
    }

    private func enable(_ rule: Rule, _ on: Bool) {
        handle(engine.setEnabled(rule.id, on), for: rule)
    }

    private func handle(_ result: EnableResult, for rule: Rule) {
        switch result {
        case .enabled, .notFound: break
        case .needsTrust: trustRuleID = rule.id
        case .needsSetup(let problems): editor = EditorRequest(rule: engine.rule(rule.id) ?? rule, problems: problems)
        }
    }

    private func importRules() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a qalm rules file. Imported rules arrive switched off and untrusted."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let added = try engine.importRules(Data(contentsOf: url))
            message = "Imported \(added.count) rule\(added.count == 1 ? "" : "s"), switched off."
        } catch {
            message = error.localizedDescription
        }
    }

    private func exportRules() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "qalm-rules.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try engine.exportData().write(to: url, options: .atomic)
            message = AutomationsPaneText.exportedText(engine.rules.count)
        } catch {
            message = "Could not export: \(error.localizedDescription)"
        }
    }
}

/// Words the pane builds from data.
enum AutomationsPaneText {
    static func deleteTitle(_ rule: Rule?) -> String {
        "Delete \"\(rule?.name ?? "rule")\"?"
    }

    static func exportedText(_ count: Int) -> String {
        "Exported \(count) rule\(count == 1 ? "" : "s")."
    }
}

private struct RuleRow: View {
    let engine: AutomationEngine
    let rule: Rule
    let enabled: Binding<Bool>
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        let status = engine.status(of: rule)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name)
                Text("When " + engine.triggerWords(rule))
                    .font(.caption).foregroundStyle(.secondary)
                Text(lastRunText).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            TagLabel(sentenceCase(status.chip), tint: tint(status))
            Toggle("On", isOn: enabled)
                .labelsHidden()
                .accessibilityLabel("Enable \(rule.name)")
            Button("Edit", action: edit)
            Button { delete() } label: { Image(systemName: "trash") }
                .accessibilityLabel("Delete \(rule.name)")
        }
        .padding(.vertical, 4)
    }

    private var lastRunText: String {
        guard let run = engine.lastRun(of: rule.id) else { return "Never run" }
        return "Last run " + run.date.formatted(date: .abbreviated, time: .shortened) + " · " + run.result.displayName
    }

    private func tint(_ status: RuleStatus) -> HUDTint {
        switch status {
        case .active: .normal
        case .off: .muted
        case .paused, .needsTrust, .needsPermission, .rateLimited, .waiting: .caution
        case .unavailable: .warning
        }
    }
}

private struct RunLogView: View {
    let entries: [RunLogEntry]
    /// The action's name as the editor shows it ("Start a timer", not `time.startTimer`).
    let verbTitle: @MainActor (String) -> String

    var body: some View {
        if entries.isEmpty {
            Text("Nothing has run yet.").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.ruleName)
                            TagLabel(entry.result.displayName, tint: entry.result == .ran ? .normal : .caution)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .standard))
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Text("Trigger value: \(entry.trigger)").font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(entry.actions.enumerated()), id: \.offset) { _, action in
                            Text(RunLogLine.action(action, title: verbTitle(action.verb)))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }
}

/// One action's line in the run log: "Ran: Start a timer (done)".
enum RunLogLine {
    static func action(_ action: ActionLogEntry, title: String) -> String {
        "\(action.outcome.displayName): \(title)" + (action.detail.map { " (\($0))" } ?? "")
    }
}

/// The one-time sheet of 10B.4: the trigger, the conditions and every action with its resolved
/// parameters, the script's path and first lines, then Trust or Ask every time.
enum TrustChoice { case trust, askEveryTime, cancel }

private struct TrustSheetView: View {
    let engine: AutomationEngine
    let rule: Rule
    let done: (TrustChoice) -> Void
    @State private var sheet: TrustSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trust \"\(rule.name)\"?")
                .font(.headline)
            Text("This rule does something outward or destructive. Trusting it lets it run without asking, until you edit it or its script changes. Or choose to be asked every time.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(sheet?.plainText ?? "Reading the rule...")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .frame(height: 220)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
            HStack {
                Button("Cancel") { done(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ask every time") { done(.askEveryTime) }
                Button("Trust this rule") { done(.trust) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background {
            // Command-W closes the sheet like Cancel. It sits in the background so it takes no space.
            Button("") { done(.cancel) }.keyboardShortcut("w", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
        .task { sheet = await engine.trustSheet(for: rule) }
    }
}
