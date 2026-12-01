import AppKit
import QalmCore
import SwiftUI

/// The rule editor (10B.5): trigger picker, condition builder, action list built from the verb
/// registry with each verb's own parameter form and drag to reorder, Test run and Run now.
struct RuleEditor: View {
    let engine: AutomationEngine
    let problems: [String]
    let close: () -> Void

    @State private var draft: Rule
    @State private var report: TestReport?
    @State private var testing = false
    @Environment(\.hudRendering) private var rendering

    init(engine: AutomationEngine, rule: Rule, problems: [String], close: @escaping () -> Void) {
        self.engine = engine
        self.problems = problems
        self.close = close
        _draft = State(initialValue: rule)
    }

    private var isSaved: Bool { engine.rule(draft.id) != nil }
    private var kind: TriggerKind? { TriggerCatalog.kind(draft.trigger.type) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !problems.isEmpty { problemsBanner }
                    section("Name") {
                        TextField("Rule name", text: $draft.name).textFieldStyle(.hud)
                    }
                    triggerSection
                    conditionsSection
                    actionsSection
                    limitsSection
                    if let report { ReportView(report: report) }
                }
                .padding(HUDMetrics.cardPadding)
            }
            Divider().overlay(HUDColor.divider(rendering.accessibility))
            footer
        }
        .frame(width: 620, height: 640)
        .background(HUDColor.panel)
    }

    // MARK: Sections

    private var problemsBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(HUDFormat.label("Before this rule can be switched on"))
                .font(HUDFont.label).tracking(HUDFont.labelTracking).foregroundStyle(HUDColor.caution)
            ForEach(problems, id: \.self) { Text("• \($0)").font(HUDFont.body).foregroundStyle(HUDColor.textPrimary) }
        }
    }

    private var triggerSection: some View {
        section("When") {
            let kinds = engine.availableTriggers()
            Picker("Trigger", selection: Binding(get: { draft.trigger.type }, set: { changeTrigger($0) })) {
                if !kinds.contains(where: { $0.id == draft.trigger.type }) {
                    Text(draft.trigger.type).tag(draft.trigger.type)
                }
                ForEach(TriggerGroup.allCases, id: \.self) { group in
                    let inGroup = kinds.filter { $0.group == group }
                    if !inGroup.isEmpty {
                        Section(group.rawValue) {
                            ForEach(inGroup) { Text($0.title).tag($0.id) }
                        }
                    }
                }
            }
            .labelsHidden()
            if let kind {
                ForEach(kind.params, id: \.key) { param in triggerParam(param) }
                if let note = kind.note {
                    Text(note).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(engine.triggerWords(draft)).font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
            }
        }
    }

    private func changeTrigger(_ id: String) {
        draft.trigger = Trigger(type: id, params: [:])
        guard let kind = TriggerCatalog.kind(id) else { return }
        for param in kind.params { if let value = param.defaultValue { draft.trigger.params[param.key] = value } }
        engine.requestPermissionIfNeeded(for: kind)    // e.g. Location for a Wi-Fi rule, asked when the rule is created
    }

    @ViewBuilder private func triggerParam(_ param: TriggerParamSpec) -> some View {
        let binding = Binding<Scalar?>(get: { draft.trigger.params[param.key] }, set: { draft.trigger.params[param.key] = $0 })
        HStack {
            Text(param.title).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).frame(width: 190, alignment: .leading)
            switch param.kind {
            case .number:
                TextField("", text: Binding(get: { binding.wrappedValue?.text ?? "" },
                                            set: { binding.wrappedValue = Double($0).map(Scalar.number) }))
                    .textFieldStyle(.hud).frame(width: 90)
            case .text, .time:
                TextField(param.kind.isTime ? "HH:mm" : "", text: Binding(get: { binding.wrappedValue?.text ?? "" },
                                                                          set: { binding.wrappedValue = .string($0) }))
                    .textFieldStyle(.hud)
            case .choice(let options):
                Picker("", selection: Binding(get: { binding.wrappedValue?.text ?? options.first ?? "" },
                                              set: { binding.wrappedValue = .string($0) })) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }.labelsHidden()
            case .weekdays:
                WeekdayPicker(days: Binding(get: { Schedule.weekdays(from: binding.wrappedValue?.text ?? "") },
                                            set: { binding.wrappedValue = .string($0.map(String.init).joined(separator: ",")) }))
            }
        }
    }

    private var conditionsSection: some View {
        section("And (all must hold)") {
            ForEach(draft.conditions.indices, id: \.self) { index in
                HStack(alignment: .top) {
                    ConditionRow(engine: engine, condition: $draft.conditions[index])
                    Button { draft.conditions.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.hudSecondary).accessibilityLabel("Remove condition")
                }
            }
            Menu("Add condition") {
                Button("Compare a reading") {
                    draft.conditions.append(.leaf(engine.availableLeaves().first?.id.rawValue ?? "power.source", .equal, .string("")))
                }
                Button("Time of day") { draft.conditions.append(.timeBetween(from: "09:00", to: "17:00")) }
                Button("Weekdays") { draft.conditions.append(.weekdays([2, 3, 4, 5, 6])) }
                Button("Has not run in the last N minutes") { draft.conditions.append(.notRunWithin(minutes: 10)) }
            }
            .menuStyle(.button).fixedSize()
        }
    }

    private var actionsSection: some View {
        section("Do (in order)") {
            let entries = engine.availableActions()
            ForEach(draft.actions) { action in
                ActionRow(entries: entries, action: binding(for: action.id), isFirst: draft.actions.first?.id == action.id,
                          isLast: draft.actions.last?.id == action.id,
                          move: { move(action.id, by: $0) }, remove: { draft.actions.removeAll { $0.id == action.id } })
                    .draggable(action.id.uuidString)
                    .dropDestination(for: String.self) { items, _ in
                        guard let moving = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                        moveBefore(moving, target: action.id)
                        return true
                    }
            }
            Menu("Add action") {
                ForEach(entries) { entry in
                    Button(entry.title) {
                        draft.actions.append(ActionSpec(verb: entry.id, params: Self.defaults(for: entry.parameters)))
                    }
                }
            }
            .menuStyle(.button).fixedSize()
            Text("Text can use {trigger.value}, {battery.percent} (any reading by its ID), {date} and {time}.")
                .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
        }
    }

    private var limitsSection: some View {
        section("Limits and confirmation") {
            HStack(spacing: 12) {
                numberField("Hold for (s)", Binding(get: { draft.limits.debounceSeconds }, set: { draft.limits.debounceSeconds = max(0, $0) }))
                numberField("Cooldown (s)", Binding(get: { draft.limits.cooldownSeconds }, set: { draft.limits.cooldownSeconds = max(0, $0) }))
                numberField("Max per hour", Binding(get: { Double(draft.limits.maxPerHour) }, set: { draft.limits.maxPerHour = max(1, Int($0)) }))
            }
            HStack {
                Text("Confirmation").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                Picker("", selection: $draft.confirm) {
                    Text("Trust this rule (outward or destructive rules ask once)").tag(ConfirmMode.none)
                    Text("Ask every time").tag(ConfirmMode.askEveryTime)
                }.labelsHidden()
                if engine.isTrusted(draft) { HUDChip("TRUSTED", tint: .normal) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Cancel") { close() }.buttonStyle(.hudSecondary)
            Spacer()
            Button("Test run") {
                testing = true
                Task {
                    report = await engine.testRun(draft)
                    testing = false
                }
            }
            .buttonStyle(.hudSecondary).disabled(testing)
            Button("Run now") {
                save()
                Task { await engine.runNow(draft.id) }
            }
            .buttonStyle(.hudSecondary)
            Button("Save") {
                save()
                close()
            }
            .buttonStyle(.hudPrimary)
        }
        .padding(HUDMetrics.cardPadding)
    }

    // MARK: Helpers

    private func save() {
        if isSaved { engine.update(draft) } else { engine.add(draft) }
        if let saved = engine.rule(draft.id) { draft = saved }
    }

    private func binding(for id: UUID) -> Binding<ActionSpec> {
        Binding(get: { draft.actions.first { $0.id == id } ?? ActionSpec(verb: "") },
                set: { new in if let i = draft.actions.firstIndex(where: { $0.id == id }) { draft.actions[i] = new } })
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = draft.actions.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard draft.actions.indices.contains(j) else { return }
        draft.actions.swapAt(i, j)
    }

    private func moveBefore(_ id: UUID, target: UUID) {
        guard id != target, let from = draft.actions.firstIndex(where: { $0.id == id }) else { return }
        let item = draft.actions.remove(at: from)
        let to = draft.actions.firstIndex(where: { $0.id == target }) ?? draft.actions.endIndex
        draft.actions.insert(item, at: to)
    }

    static func defaults(for parameters: [VerbParameter]) -> [String: VerbValue] {
        var out: [String: VerbValue] = [:]
        for p in parameters {
            switch p.kind {
            case .text: out[p.name] = .text("")
            case .number(let range): out[p.name] = .number(range.lowerBound)
            case .flag: out[p.name] = .flag(false)
            case .choice(let options): if let first = options.first { out[p.name] = .choice(first) }
            case .duration: out[p.name] = .duration(seconds: 60)
            case .app, .file, .url: break
            }
        }
        return out
    }

    private func numberField(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
            TextField("", text: Binding(get: { Scalar.number(value.wrappedValue).text },
                                        set: { if let v = Double($0) { value.wrappedValue = v } }))
                .textFieldStyle(.hud).frame(width: 90)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HUDFormat.label(title)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            content()
        }
    }
}

private extension TriggerParamSpec.Kind {
    var isTime: Bool { if case .time = self { true } else { false } }
}

// MARK: - Weekdays, conditions, actions

private struct WeekdayPicker: View {
    @Binding var days: [Int]
    private let names = ["S", "M", "T", "W", "T", "F", "S"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...7, id: \.self) { day in
                let on = days.contains(day)
                Button(names[day - 1]) {
                    if on { days.removeAll { $0 == day } } else { days = (days + [day]).sorted() }
                }
                .buttonStyle(HUDButtonStyle(on ? .primary : .secondary))
                .accessibilityLabel(Schedule.weekdayNames([day]))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

private struct ConditionRow: View {
    let engine: AutomationEngine
    @Binding var condition: Condition

    var body: some View {
        HStack {
            switch condition {
            case .leaf(let leaf, let op, let value):
                Picker("", selection: Binding(get: { leaf }, set: { condition = .leaf($0, op, value) })) {
                    if !engine.availableLeaves().contains(where: { $0.id.rawValue == leaf }) { Text(leaf).tag(leaf) }
                    ForEach(engine.availableLeaves()) { Text($0.id.rawValue).tag($0.id.rawValue) }
                }.labelsHidden().frame(width: 190)
                Picker("", selection: Binding(get: { op }, set: { condition = .leaf(leaf, $0, value) })) {
                    ForEach(CompareOp.allCases, id: \.self) { Text($0.words).tag($0) }
                }.labelsHidden().frame(width: 120)
                TextField("value", text: Binding(get: { value.text }, set: { condition = .leaf(leaf, op, Self.scalar($0)) }))
                    .textFieldStyle(.hud)
            case .timeBetween(let from, let to):
                Text("Time is between").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                TextField("HH:mm", text: Binding(get: { from }, set: { condition = .timeBetween(from: $0, to: to) }))
                    .textFieldStyle(.hud).frame(width: 80)
                Text("and").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                TextField("HH:mm", text: Binding(get: { to }, set: { condition = .timeBetween(from: from, to: $0) }))
                    .textFieldStyle(.hud).frame(width: 80)
            case .weekdays(let days):
                Text("Day is").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                WeekdayPicker(days: Binding(get: { days }, set: { condition = .weekdays($0) }))
            case .notRunWithin(let minutes):
                Text("Has not run in the last").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                TextField("", text: Binding(get: { String(minutes) }, set: { condition = .notRunWithin(minutes: Int($0) ?? minutes) }))
                    .textFieldStyle(.hud).frame(width: 70)
                Text("minutes").font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
            }
        }
    }

    /// `true` and `false` compare flags, numbers compare numerically, anything else is text.
    private static func scalar(_ text: String) -> Scalar {
        switch text.lowercased() {
        case "true": .bool(true)
        case "false": .bool(false)
        default: Double(text).map(Scalar.number) ?? .string(text)
        }
    }
}

private struct ActionRow: View {
    let entries: [ActionEntry]
    @Binding var action: ActionSpec
    let isFirst: Bool
    let isLast: Bool
    let move: (Int) -> Void
    let remove: () -> Void
    @Environment(\.hudRendering) private var rendering

    private var entry: ActionEntry? { entries.first { $0.id == action.verb } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "line.3.horizontal").foregroundStyle(HUDColor.textTertiary).accessibilityHidden(true)
                Picker("", selection: Binding(get: { action.verb }, set: { id in
                    action.verb = id
                    action.params = RuleEditor.defaults(for: entries.first { $0.id == id }?.parameters ?? [])
                })) {
                    if entry == nil { Text(action.verb.isEmpty ? "Choose an action" : "\(action.verb) (unavailable)").tag(action.verb) }
                    ForEach(entries) { Text($0.title).tag($0.id) }
                }.labelsHidden()
                if let effect = entry?.effect, effect != .benign {
                    HUDChip(effect == .destructive ? "DESTRUCTIVE" : "OUTWARD", tint: .caution)
                }
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.hudSecondary).disabled(isFirst).accessibilityLabel("Move up")
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.hudSecondary).disabled(isLast).accessibilityLabel("Move down")
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.hudSecondary).accessibilityLabel("Remove action")
            }
            if let entry {
                ForEach(entry.parameters, id: \.name) { parameter in
                    ParameterField(parameter: parameter, value: Binding(
                        get: { action.params[parameter.name] },
                        set: { action.params[parameter.name] = $0 }))
                }
            }
            Toggle("Continue with the next action if this one fails", isOn: $action.continueOnError)
                .toggleStyle(.hud)
        }
        .padding(8)
        .background(HUDColor.inset)
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
    }
}

/// Each verb supplies its own parameter form: one control per `VerbParameter.Kind`.
private struct ParameterField: View {
    let parameter: VerbParameter
    @Binding var value: VerbValue?

    var body: some View {
        HStack {
            Text(parameter.title + (parameter.isRequired ? "" : " (optional)"))
                .font(HUDFont.body).foregroundStyle(HUDColor.textSecondary).frame(width: 190, alignment: .leading)
            switch parameter.kind {
            case .text:
                TextField("", text: Binding(get: { value?.text ?? "" }, set: { value = .text($0) })).textFieldStyle(.hud)
            case .number(let range):
                TextField("\(Scalar.number(range.lowerBound).text) to \(Scalar.number(range.upperBound).text)",
                          text: Binding(get: { value?.number.map { Scalar.number($0).text } ?? "" },
                                        set: { value = Double($0).map(VerbValue.number) }))
                    .textFieldStyle(.hud).frame(width: 120)
            case .flag:
                Toggle("", isOn: Binding(get: { value?.flag ?? false }, set: { value = .flag($0) })).toggleStyle(.hud).labelsHidden()
            case .choice(let options):
                Picker("", selection: Binding(get: { value?.choice ?? options.first ?? "" }, set: { value = .choice($0) })) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }.labelsHidden()
            case .app:
                TextField("Bundle ID, e.g. com.apple.Safari", text: Binding(get: { value?.bundleID ?? "" }, set: { value = .app(bundleID: $0) }))
                    .textFieldStyle(.hud)
            case .file:
                TextField("Path", text: Binding(get: { value?.fileURL?.path ?? "" }, set: { value = .file(URL(fileURLWithPath: $0)) }))
                    .textFieldStyle(.hud)
                Button("Choose") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url { value = .file(url) }
                }.buttonStyle(.hudSecondary)
            case .url:
                TextField("https://", text: Binding(get: { value?.url?.absoluteString ?? "" },
                                                    set: { value = URL(string: $0).map(VerbValue.url) }))
                    .textFieldStyle(.hud)
            case .duration:
                TextField("seconds", text: Binding(get: { value?.seconds.map { Scalar.number($0).text } ?? "" },
                                                   set: { value = Double($0).map { .duration(seconds: $0) } }))
                    .textFieldStyle(.hud).frame(width: 120)
            }
        }
    }
}

/// What Test run found: the conditions against current values, and what each action would do.
private struct ReportView: View {
    let report: TestReport

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(HUDFormat.label("Test run · nothing was changed"))
                .font(HUDFont.label).tracking(HUDFont.labelTracking).foregroundStyle(HUDColor.accent)
            ForEach(Array(report.conditions.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top) {
                    HUDChip(line.holds ? "HOLDS" : "DOES NOT HOLD", tint: line.holds ? .normal : .caution)
                    Text("\(line.text) (\(line.detail))").font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                }
            }
            if !report.conditionsHold {
                Text("The rule would not run now: a condition does not hold.")
                    .font(HUDFont.body).foregroundStyle(HUDColor.caution)
            }
            ForEach(Array(report.actions.enumerated()), id: \.offset) { index, line in
                Text("\(index + 1). \(line.description)").font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if report.needsTrust {
                Text("Switching this rule on will first show what it does and ask you to trust it.")
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
            }
        }
        .padding(8)
        .background(HUDColor.inset)
    }
}
