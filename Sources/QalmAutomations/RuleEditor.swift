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
            Form {
                if !problems.isEmpty { problemsBanner }
                Section("Name") {
                    TextField("Rule name", text: $draft.name)
                }
                triggerSection
                conditionsSection
                actionsSection
                limitsSection
                if let report { ReportView(report: report) }
            }
            .formStyle(.grouped)
            Divider()
            footer
        }
        .frame(width: 620, height: 640)
    }

    // MARK: Sections

    private var problemsBanner: some View {
        Section {
            ForEach(problems, id: \.self) { Text("• \($0)") }
        } header: {
            Text("Before this rule can be switched on")
                .foregroundStyle(.orange)
        }
    }

    private var triggerSection: some View {
        Section {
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
            if let kind {
                ForEach(kind.params, id: \.key) { param in triggerParam(param) }
                if let note = kind.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(engine.triggerWords(draft)).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("When")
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
        switch param.kind {
        case .number:
            TextField(param.title, text: Binding(get: { binding.wrappedValue?.text ?? "" },
                                                 set: { binding.wrappedValue = Double($0).map(Scalar.number) }))
        case .text, .time:
            TextField(param.title, text: Binding(get: { binding.wrappedValue?.text ?? "" },
                                                 set: { binding.wrappedValue = .string($0) }),
                      prompt: Text(param.kind.isTime ? "HH:mm" : ""))
        case .choice(let options):
            Picker(param.title, selection: Binding(get: { binding.wrappedValue?.text ?? options.first ?? "" },
                                                   set: { binding.wrappedValue = .string($0) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        case .weekdays:
            LabeledContent(param.title) {
                WeekdayPicker(days: Binding(get: { Schedule.weekdays(from: binding.wrappedValue?.text ?? "") },
                                            set: { binding.wrappedValue = .string($0.map(String.init).joined(separator: ",")) }))
            }
        }
    }

    private var conditionsSection: some View {
        Section("And (all must hold)") {
            ForEach(draft.conditions.indices, id: \.self) { index in
                HStack(alignment: .top) {
                    ConditionRow(engine: engine, condition: $draft.conditions[index])
                    Button { draft.conditions.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove condition")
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
        Section {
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
        } header: {
            Text("Do (in order)")
        } footer: {
            Text("Text can use {trigger.value}, {battery.percent} (any reading by its ID), {date} and {time}.")
        }
    }

    private var limitsSection: some View {
        Section("Limits and confirmation") {
            numberField("Hold for (s)", Binding(get: { draft.limits.debounceSeconds }, set: { draft.limits.debounceSeconds = max(0, $0) }))
            numberField("Cooldown (s)", Binding(get: { draft.limits.cooldownSeconds }, set: { draft.limits.cooldownSeconds = max(0, $0) }))
            numberField("Max per hour", Binding(get: { Double(draft.limits.maxPerHour) }, set: { draft.limits.maxPerHour = max(1, Int($0)) }))
            Picker("Confirmation", selection: $draft.confirm) {
                Text("Trust this rule (outward or destructive rules ask once)").tag(ConfirmMode.none)
                Text("Ask every time").tag(ConfirmMode.askEveryTime)
            }
            if engine.isTrusted(draft) {
                LabeledContent("Status") { TagLabel("Trusted", tint: .normal) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button("Test run") {
                testing = true
                Task {
                    report = await engine.testRun(draft)
                    testing = false
                }
            }
            .disabled(testing)
            Button("Run now") {
                save()
                Task { await engine.runNow(draft.id) }
            }
            Button("Save") {
                save()
                close()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background {
            // Command-W closes the editor like Cancel. It sits in the background so it takes no space.
            Button("") { close() }.keyboardShortcut("w", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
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
        TextField(title, text: Binding(get: { Scalar.number(value.wrappedValue).text },
                                       set: { if let v = Double($0) { value.wrappedValue = v } }))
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
                Toggle(names[day - 1], isOn: Binding(
                    get: { on },
                    set: { _ in
                        if on { days.removeAll { $0 == day } } else { days = (days + [day]).sorted() }
                    }))
                    .toggleStyle(.button)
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
                Picker("Reading", selection: Binding(get: { leaf }, set: { condition = .leaf($0, op, value) })) {
                    if !engine.availableLeaves().contains(where: { $0.id.rawValue == leaf }) { Text(leaf).tag(leaf) }
                    ForEach(engine.availableLeaves()) { Text($0.id.rawValue).tag($0.id.rawValue) }
                }.labelsHidden().frame(width: 190)
                Picker("Comparison", selection: Binding(get: { op }, set: { condition = .leaf(leaf, $0, value) })) {
                    ForEach(CompareOp.allCases, id: \.self) { Text($0.words).tag($0) }
                }.labelsHidden().frame(width: 120)
                TextField("Value", text: Binding(get: { value.text }, set: { condition = .leaf(leaf, op, Self.scalar($0)) }))
                    .labelsHidden()
            case .timeBetween(let from, let to):
                Text("Time is between").foregroundStyle(.secondary)
                TextField("From", text: Binding(get: { from }, set: { condition = .timeBetween(from: $0, to: to) }),
                          prompt: Text("HH:mm"))
                    .labelsHidden().frame(width: 80)
                Text("and").foregroundStyle(.secondary)
                TextField("To", text: Binding(get: { to }, set: { condition = .timeBetween(from: from, to: $0) }),
                          prompt: Text("HH:mm"))
                    .labelsHidden().frame(width: 80)
            case .weekdays(let days):
                Text("Day is").foregroundStyle(.secondary)
                WeekdayPicker(days: Binding(get: { days }, set: { condition = .weekdays($0) }))
            case .notRunWithin(let minutes):
                Text("Has not run in the last").foregroundStyle(.secondary)
                TextField("Minutes", text: Binding(get: { String(minutes) }, set: { condition = .notRunWithin(minutes: Int($0) ?? minutes) }))
                    .labelsHidden().frame(width: 70)
                Text("minutes").foregroundStyle(.secondary)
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

    private var entry: ActionEntry? { entries.first { $0.id == action.verb } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                Picker("Action", selection: Binding(get: { action.verb }, set: { id in
                    action.verb = id
                    action.params = RuleEditor.defaults(for: entries.first { $0.id == id }?.parameters ?? [])
                })) {
                    if entry == nil { Text(action.verb.isEmpty ? "Choose an action" : "\(action.verb) (unavailable)").tag(action.verb) }
                    ForEach(entries) { Text($0.title).tag($0.id) }
                }.labelsHidden()
                if let effect = entry?.effect, effect != .benign {
                    TagLabel(effect == .destructive ? "Destructive" : "Outward", tint: .caution)
                }
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(isFirst).accessibilityLabel("Move up")
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(isLast).accessibilityLabel("Move down")
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Remove action")
            }
            if let entry {
                ForEach(entry.parameters, id: \.name) { parameter in
                    ParameterField(parameter: parameter, value: Binding(
                        get: { action.params[parameter.name] },
                        set: { action.params[parameter.name] = $0 }))
                }
            }
            Toggle("Continue with the next action if this one fails", isOn: $action.continueOnError)
        }
        .padding(.vertical, 4)
    }
}

/// Each verb supplies its own parameter form: one control per `VerbParameter.Kind`.
private struct ParameterField: View {
    let parameter: VerbParameter
    @Binding var value: VerbValue?

    private var title: String { parameter.title + (parameter.isRequired ? "" : " (optional)") }

    var body: some View {
        switch parameter.kind {
        case .text:
            TextField(title, text: Binding(get: { value?.text ?? "" }, set: { value = .text($0) }))
        case .number(let range):
            TextField(title,
                      text: Binding(get: { value?.number.map { Scalar.number($0).text } ?? "" },
                                    set: { value = Double($0).map(VerbValue.number) }),
                      prompt: Text("\(Scalar.number(range.lowerBound).text) to \(Scalar.number(range.upperBound).text)"))
        case .flag:
            Toggle(title, isOn: Binding(get: { value?.flag ?? false }, set: { value = .flag($0) }))
        case .choice(let options):
            Picker(title, selection: Binding(get: { value?.choice ?? options.first ?? "" }, set: { value = .choice($0) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        case .app:
            TextField(title, text: Binding(get: { value?.bundleID ?? "" }, set: { value = .app(bundleID: $0) }),
                      prompt: Text("Bundle ID, e.g. com.apple.Safari"))
        case .file:
            HStack {
                TextField(title, text: Binding(get: { value?.fileURL?.path ?? "" }, set: { value = .file(URL(fileURLWithPath: $0)) }),
                          prompt: Text("Path"))
                Button("Choose") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url { value = .file(url) }
                }
            }
        case .url:
            TextField(title, text: Binding(get: { value?.url?.absoluteString ?? "" },
                                           set: { value = URL(string: $0).map(VerbValue.url) }),
                      prompt: Text("https://"))
        case .duration:
            TextField(title, text: Binding(get: { value?.seconds.map { Scalar.number($0).text } ?? "" },
                                           set: { value = Double($0).map { .duration(seconds: $0) } }),
                      prompt: Text("seconds"))
        }
    }
}

/// What Test run found: the conditions against current values, and what each action would do.
private struct ReportView: View {
    let report: TestReport

    var body: some View {
        Section("Test run · nothing was changed") {
            ForEach(Array(report.conditions.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top) {
                    TagLabel(line.holds ? "Holds" : "Does not hold", tint: line.holds ? .normal : .caution)
                    Text("\(line.text) (\(line.detail))")
                }
            }
            if !report.conditionsHold {
                Text("The rule would not run now: a condition does not hold.")
                    .foregroundStyle(.orange)
            }
            ForEach(Array(report.actions.enumerated()), id: \.offset) { index, line in
                Text("\(index + 1). \(line.description)")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if report.needsTrust {
                Text("Switching this rule on will first show what it does and ask you to trust it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
