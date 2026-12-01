import AppKit
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Automations (10B.5): the list, the pause switch, the log, Import and Export.
struct AutomationsPane: View {
    let host: AutomationsHost

    var body: some View {
        if let engine = host.engine {
            AutomationsList(engine: engine)
        } else {
            Text("Automations are switched off. Turn the feature on to write rules.")
                .font(HUDFont.prose)
                .foregroundStyle(HUDColor.textSecondary)
                .padding(HUDMetrics.cardPadding)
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
    @Environment(\.hudRendering) private var rendering
    @State private var editor: EditorRequest?
    @State private var trustRuleID: String?
    @State private var showLog = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Automations run only while qalm is running. Nothing is installed in macOS: no login scripts, no background agents.")
                    .font(HUDFont.prose)
                    .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                    .fixedSize(horizontal: false, vertical: true)

                controls
                if let error = engine.lastError ?? message {
                    Text(error).font(HUDFont.body).foregroundStyle(HUDColor.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if engine.rules.isEmpty {
                    Text("No rules yet. Add one from a template or start a new rule.")
                        .font(HUDFont.body).foregroundStyle(HUDColor.textTertiary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(engine.rules) { rule in
                            RuleRow(engine: engine, rule: rule,
                                    enabled: Binding(get: { rule.enabled }, set: { enable(rule, $0) }),
                                    edit: { editor = EditorRequest(rule: rule) },
                                    delete: { engine.delete(rule.id) })
                            Divider().overlay(HUDColor.divider(rendering.accessibility))
                        }
                    }
                }

                DisclosureGroup(isExpanded: $showLog) {
                    RunLogView(entries: engine.runLog)
                } label: {
                    Text(HUDFormat.label("Run log · last \(RunLogEntry.capacity) runs"))
                        .font(HUDFont.label).tracking(HUDFont.labelTracking)
                        .foregroundStyle(HUDColor.textSecondary)
                }
            }
            .padding(HUDMetrics.cardPadding)
        }
        .background(HUDColor.panel)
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
            .toggleStyle(.hud)
            if engine.isPaused { HUDChip("RULES PAUSED", tint: .caution, glyph: "pause.circle") }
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
            Button("Import") { importRules() }.buttonStyle(.hudSecondary)
            Button("Export") { exportRules() }.buttonStyle(.hudSecondary)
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
            message = "Exported \(engine.rules.count) rules."
        } catch {
            message = "Could not export: \(error.localizedDescription)"
        }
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
                Text(rule.name).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                Text("WHEN " + engine.triggerWords(rule))
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                Text(lastRunText).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            }
            Spacer(minLength: 8)
            HUDChip(status.chip, tint: tint(status))
            Toggle("On", isOn: enabled)
                .toggleStyle(.hud).labelsHidden()
                .accessibilityLabel("Enable \(rule.name)")
            Button("Edit", action: edit).buttonStyle(.hudSecondary)
            Button { delete() } label: { Image(systemName: "trash") }
                .buttonStyle(.hudSecondary).accessibilityLabel("Delete \(rule.name)")
        }
        .padding(.vertical, 8)
    }

    private var lastRunText: String {
        guard let run = engine.lastRun(of: rule.id) else { return "Never run" }
        return "Last run " + run.date.formatted(date: .abbreviated, time: .shortened) + " · " + run.result.rawValue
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
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        if entries.isEmpty {
            Text("Nothing has run yet.").font(HUDFont.body).foregroundStyle(HUDColor.textTertiary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.ruleName).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                            HUDChip(entry.result.rawValue.uppercased(), tint: entry.result == .ran ? .normal : .caution)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .standard))
                                .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                        }
                        Text("Trigger value: \(entry.trigger)").font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                        ForEach(Array(entry.actions.enumerated()), id: \.offset) { _, action in
                            Text("\(action.outcome.rawValue): \(action.verb)" + (action.detail.map { " (\($0))" } ?? ""))
                                .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                    Divider().overlay(HUDColor.divider(rendering.accessibility))
                }
            }
        }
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
        VStack(alignment: .leading, spacing: 10) {
            Text(HUDFormat.label("Trust \"\(rule.name)\"?"))
                .font(HUDFont.label).tracking(HUDFont.labelTracking).foregroundStyle(HUDColor.textPrimary)
            Text("This rule does something outward or destructive. Trusting it lets it run without asking, until you edit it or its script changes. Or choose to be asked every time.")
                .font(HUDFont.prose).foregroundStyle(HUDColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(sheet?.plainText ?? "Reading the rule...")
                    .font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .frame(height: 220)
            .background(HUDColor.inset)
            HStack {
                Button("Cancel") { done(.cancel) }.buttonStyle(.hudSecondary)
                Spacer()
                Button("Ask every time") { done(.askEveryTime) }.buttonStyle(.hudSecondary)
                Button("Trust this rule") { done(.trust) }.buttonStyle(.hudPrimary)
            }
        }
        .padding(HUDMetrics.cardPadding)
        .frame(width: 520)
        .background(HUDColor.panel)
        .task { sheet = await engine.trustSheet(for: rule) }
    }
}
