import Foundation
import QalmCore
import SwiftUI

// The sheet that makes or edits one standing grant (Autopilot v3 PRD 8.2 "How a grant is made",
// 9.9). The logic lives in `GrantForm`, a plain value the tests drive; the view only binds to it.

/// The state of the grant sheet and the rules that turn it into an `AutonomyGrant`.
struct GrantForm: Equatable {
    /// The constraint fields a class uses; the sheet shows exactly these.
    enum Field: Hashable { case recipients, maxPerDay, attachments, fileTypes, olderThan, maxPerRun, sourceFolders }

    var id: String
    var actionClass: ActionClass
    var targetKind: AutonomyGrant.Target.Kind
    /// The app bundle ID, site domain, folder path, shortcut name, or "server tool".
    var targetText: String
    var recipientRule: AutonomyGrant.RecipientRule?
    var recipientsText: String
    var domainsText: String
    var attachmentsText: String
    var fileTypesText: String
    var sourceFoldersText: String
    var maxPerDay: Int?
    var maxPerRun: Int?
    var olderThanDays: Int?
    var expiryEnabled: Bool
    var expiry: Date

    // What an untouched field must give back exactly (a folder URL is rebuilt from text otherwise).
    private let original: AutonomyGrant?
    private let createdAt: Date
    private let origin: String
    private let uses: Int
    private let lastUsedAt: Date?

    /// The classes a grant may cover, in the order of the PRD table.
    static let grantableClasses: [ActionClass] = ActionClass.known.filter(\.isGrantable)

    static let sendClasses: Set<ActionClass> = [.sendEmail, .sendMessage, .calendarInvite]

    /// A blank form for Settings > Add.
    init(now: Date = Date()) {
        let first = ActionClass.sendEmail
        id = UUID().uuidString
        actionClass = first
        targetKind = Self.targetKinds(for: first).first ?? .app
        targetText = ""
        recipientRule = .contacts
        recipientsText = ""; domainsText = ""; attachmentsText = ""; fileTypesText = ""; sourceFoldersText = ""
        maxPerDay = nil; maxPerRun = nil; olderThanDays = nil
        expiryEnabled = false
        expiry = now.addingTimeInterval(30 * 86_400)
        original = nil
        createdAt = now
        origin = "Settings"
        uses = 0
        lastUsedAt = nil
    }

    /// A form pre-filled from a grant (a suggestion on a confirmation card, or one being edited).
    init(grant: AutonomyGrant, now: Date = Date()) {
        id = grant.id
        actionClass = grant.actionClass
        targetKind = grant.target.kind
        targetText = Self.text(of: grant.target)
        let c = grant.constraints
        recipientRule = c.rule
        recipientsText = (c.recipients ?? []).joined(separator: ", ")
        domainsText = (c.recipientDomains ?? []).joined(separator: ", ")
        attachmentsText = (c.attachments ?? []).joined(separator: ", ")
        fileTypesText = c.fileFilter ?? ""
        sourceFoldersText = (c.sourceFolders ?? []).map(Self.path).joined(separator: ", ")
        maxPerDay = c.maxPerDay; maxPerRun = c.maxPerRun; olderThanDays = c.olderThanDays
        expiryEnabled = c.expiresAt != nil
        expiry = c.expiresAt ?? now.addingTimeInterval(30 * 86_400)
        original = grant
        createdAt = grant.createdAt
        origin = grant.origin
        uses = grant.uses
        lastUsedAt = grant.lastUsedAt
    }

    // MARK: Which fields apply

    /// Target kinds a class allows, in a stable order.
    static func targetKinds(for actionClass: ActionClass) -> [AutonomyGrant.Target.Kind] {
        AutonomyGrant.Target.Kind.allCases.filter { actionClass.grantTargetKinds.contains($0) }
    }

    static func fields(for actionClass: ActionClass) -> Set<Field> {
        switch actionClass {
        case .sendEmail: [.recipients, .attachments, .maxPerDay]
        case .sendMessage: [.recipients, .attachments, .maxPerDay]
        case .calendarInvite: [.recipients, .maxPerDay]
        case .deleteTrash: [.fileTypes, .olderThan, .maxPerRun, .maxPerDay]
        case .shareFile: [.sourceFolders, .maxPerDay]
        case .writeOverwrite: [.fileTypes, .maxPerRun, .maxPerDay]
        default: [.maxPerDay]
        }
    }

    var fields: Set<Field> { Self.fields(for: actionClass) }
    var allowedTargetKinds: [AutonomyGrant.Target.Kind] { Self.targetKinds(for: actionClass) }

    /// Changes the class and moves the target kind onto one the class allows.
    mutating func setClass(_ newClass: ActionClass) {
        guard newClass != actionClass else { return }
        actionClass = newClass
        if !allowedTargetKinds.contains(targetKind) {
            targetKind = allowedTargetKinds.first ?? targetKind
            targetText = ""
        }
        if fields.contains(.recipients), recipientRule == nil { recipientRule = .contacts }
    }

    mutating func setTargetKind(_ kind: AutonomyGrant.Target.Kind) {
        guard kind != targetKind, allowedTargetKinds.contains(kind) else { return }
        targetKind = kind
        targetText = ""
    }

    // MARK: Text for the target field

    static func targetPrompt(for kind: AutonomyGrant.Target.Kind) -> String {
        switch kind {
        case .app: "App bundle ID, such as com.apple.mail"
        case .site: "Site domain, such as example.com"
        case .folder: "Folder path, such as ~/Downloads"
        case .shortcut: "Shortcut name"
        case .mcpTool: "Server and tool, such as notes add"
        }
    }

    static func kindTitle(_ kind: AutonomyGrant.Target.Kind) -> String {
        switch kind {
        case .app: "App"
        case .site: "Site"
        case .folder: "Folder"
        case .shortcut: "Shortcut"
        case .mcpTool: "MCP tool"
        }
    }

    static func ruleTitle(_ rule: AutonomyGrant.RecipientRule?) -> String {
        switch rule {
        case nil: "Anyone"
        case .contacts?: "People in my contacts"
        case .addresses?: "Only these addresses"
        case .domains?: "Anyone at these domains"
        case .replyToSender?: "Only the sender I am replying to"
        }
    }

    private static func text(of target: AutonomyGrant.Target) -> String {
        switch target {
        case .app(let s), .site(let s), .shortcut(let s): s
        case .folder(let url): path(url)
        case .mcpTool(let server, let tool): "\(server) \(tool)"
        }
    }

    private static func path(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
    private static func fileURL(_ text: String) -> URL { URL(fileURLWithPath: (text as NSString).expandingTildeInPath) }

    private static func list(_ text: String) -> [String] {
        text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var trimmedTarget: String { targetText.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Building

    private func target() -> AutonomyGrant.Target? {
        let text = trimmedTarget
        guard !text.isEmpty else { return nil }
        // An untouched target is returned as it came, so a suggestion is saved unchanged.
        if let original, original.target.kind == targetKind, Self.text(of: original.target) == text { return original.target }
        switch targetKind {
        case .app: return .app(text)
        case .site: return .site(text.lowercased())
        case .folder: return .folder(Self.fileURL(text))
        case .shortcut: return .shortcut(text)
        case .mcpTool:
            let parts = text.split(whereSeparator: { " /".contains($0) }).map(String.init)
            guard parts.count >= 2 else { return nil }
            return .mcpTool(server: parts[0], tool: parts.dropFirst().joined(separator: " "))
        }
    }

    private func sourceFolders() -> [URL] {
        let originalFolders = original?.constraints.sourceFolders ?? []
        return Self.list(sourceFoldersText).map { text in
            originalFolders.first { Self.path($0) == text } ?? Self.fileURL(text)
        }
    }

    /// What is wrong with the form, in words; nil when it can be saved.
    var problem: String? {
        guard actionClass.isGrantable else { return "\(actionClass.title) can never be granted. A background task always asks." }
        guard allowedTargetKinds.contains(targetKind) else { return "Choose where this applies." }
        if trimmedTarget.isEmpty { return "Enter \(Self.kindTitle(targetKind).lowercased()) this applies to." }
        if target() == nil { return "Enter both the server and the tool." }
        if fields.contains(.recipients) {
            switch recipientRule {
            case .addresses?: if Self.list(recipientsText).isEmpty { return "List at least one address." }
            case .domains?: if Self.list(domainsText).isEmpty { return "List at least one domain." }
            default: break
            }
        }
        if fields.contains(.sourceFolders), Self.list(sourceFoldersText).isEmpty { return "List the folders files may be shared from." }
        for (value, name) in [(maxPerDay, "per day"), (maxPerRun, "per task"), (olderThanDays, "older than")] {
            if let value, value < 1 { return "The limit \(name) must be at least 1." }
        }
        return nil
    }

    /// Cautions that do not block saving: a wider grant than the narrowest one.
    var hints: [String] {
        var hints: [String] = []
        if fields.contains(.recipients), actionClass != .calendarInvite, recipientRule == nil {
            hints.append("Anyone can receive these without asking. A narrower rule is safer.")
        }
        if fields.contains(.maxPerDay), maxPerDay == nil { hints.append("No daily limit.") }
        if !expiryEnabled { hints.append("This grant does not expire until you revoke it.") }
        return hints
    }

    var canSave: Bool { problem == nil }

    /// Why the engine would refuse `grant` (a validation failure, or a class other than the one a
    /// confirmation card asked about); nil when it would be accepted. Mirrors the engine's
    /// `acceptGrant` so the sheet can say so before anything is sent.
    static func refusal(of grant: AutonomyGrant, expected: ActionClass?) -> String? {
        if let expected, grant.actionClass != expected {
            return "The grant is for \(grant.actionClass.rawValue), not \(expected.rawValue)."
        }
        return grant.refusalReason
    }

    /// The grant this form describes, or nil while `problem` is set.
    func build() -> AutonomyGrant? {
        guard problem == nil, let target = target() else { return nil }
        var c = AutonomyGrant.Constraints()
        let f = fields
        if f.contains(.recipients) {
            c.recipientRule = recipientRule?.rawValue
            if recipientRule == .addresses { c.recipients = Self.list(recipientsText) }
            if recipientRule == .domains { c.recipientDomains = Self.list(domainsText) }
        }
        if f.contains(.attachments) {
            let names = Self.list(attachmentsText)
            c.attachments = names.isEmpty ? nil : names
        }
        if f.contains(.fileTypes) {
            let text = fileTypesText.trimmingCharacters(in: .whitespacesAndNewlines)
            c.fileFilter = text.isEmpty ? nil : text
        }
        if f.contains(.sourceFolders) { c.sourceFolders = sourceFolders() }
        if f.contains(.maxPerDay) { c.maxPerDay = maxPerDay }
        if f.contains(.maxPerRun) { c.maxPerRun = maxPerRun }
        if f.contains(.olderThan) { c.olderThanDays = olderThanDays }
        c.expiresAt = expiryEnabled ? (original?.constraints.expiresAt == expiry ? original?.constraints.expiresAt : expiry) : nil
        return AutonomyGrant(id: id, actionClass: actionClass, target: target, constraints: c, createdAt: createdAt,
                             origin: origin, uses: uses, lastUsedAt: lastUsedAt)
    }

    /// The one-line summary shown live under the form.
    @MainActor var summary: String {
        build()?.summary(appName: { AutopilotText.appName($0) }) ?? (problem ?? "")
    }
}

// MARK: View

/// Make or edit one grant. `onSave` returns why the engine refused it, or nil once it is saved
/// (the sheet then closes); Cancel closes without calling it.
struct GrantSheet: View {
    @State private var form: GrantForm
    @State private var refusal: String?
    let title: String
    let expectedClass: ActionClass?
    let onSave: (AutonomyGrant) -> String?
    let onCancel: () -> Void

    /// `expectedClass`: set when opened from a confirmation card; a grant for another class, or
    /// one the store would refuse, keeps the sheet open with the reason instead of being sent.
    init(grant: AutonomyGrant? = nil, title: String? = nil, expectedClass: ActionClass? = nil, onSave: @escaping (AutonomyGrant) -> String?, onCancel: @escaping () -> Void) {
        _form = State(initialValue: grant.map { GrantForm(grant: $0) } ?? GrantForm())
        self.title = title ?? (grant == nil ? "Add a grant" : "Edit grant")
        self.expectedClass = expectedClass
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Allow", selection: Binding(get: { form.actionClass }, set: { form.setClass($0) })) {
                        ForEach(GrantForm.grantableClasses, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Applies to", selection: Binding(get: { form.targetKind }, set: { form.setTargetKind($0) })) {
                        ForEach(form.allowedTargetKinds, id: \.self) { Text(GrantForm.kindTitle($0)).tag($0) }
                    }
                    TextField(GrantForm.targetPrompt(for: form.targetKind), text: $form.targetText)
                } header: {
                    Text(title)
                }
                constraintsSection
                Section("Expires") {
                    Toggle("Stop allowing on a date", isOn: $form.expiryEnabled)
                    if form.expiryEnabled {
                        DatePicker("Expires", selection: $form.expiry, displayedComponents: .date)
                    }
                }
                Section {
                    Text(form.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let message = form.problem ?? refusal {
                        Text(message).font(.callout).foregroundStyle(MetricState.warning.color)
                    }
                    ForEach(form.hints, id: \.self) { hint in
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("This grant")
                } footer: {
                    Text("A background task will do this without asking, only for what matches. You can revoke it any time in Settings > Background tasks.")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let grant = form.build() else { return }
                    refusal = GrantForm.refusal(of: grant, expected: expectedClass) ?? onSave(grant)
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!form.canSave)
            }
            .padding(NativeMetrics.padding)
        }
        .frame(minWidth: 460, minHeight: 440)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var constraintsSection: some View {
        let fields = form.fields
        Section("Limits") {
            if fields.contains(.recipients) {
                Picker("Who may receive", selection: $form.recipientRule) {
                    ForEach(rules, id: \.self) { Text(GrantForm.ruleTitle($0)).tag($0) }
                }
                if form.recipientRule == .addresses {
                    TextField("Addresses, separated by commas", text: $form.recipientsText)
                }
                if form.recipientRule == .domains {
                    TextField("Domains, such as example.com", text: $form.domainsText)
                }
            }
            if fields.contains(.attachments) {
                TextField("Attachments allowed, by file name (none if empty)", text: $form.attachmentsText)
            }
            if fields.contains(.fileTypes) {
                TextField("File types, such as pdf, png (any if empty)", text: $form.fileTypesText)
            }
            if fields.contains(.sourceFolders) {
                TextField("Share only from these folders, separated by commas", text: $form.sourceFoldersText)
            }
            if fields.contains(.olderThan) { optionalStepper("Only items older than", unit: "days", value: $form.olderThanDays, initial: 30) }
            if fields.contains(.maxPerRun) { optionalStepper("At most", unit: "per task", value: $form.maxPerRun, initial: 10) }
            if fields.contains(.maxPerDay) { optionalStepper("At most", unit: "per day", value: $form.maxPerDay, initial: 5) }
        }
    }

    private var rules: [AutonomyGrant.RecipientRule?] {
        [nil, .contacts, .addresses, .domains, .replyToSender]
    }

    private func optionalStepper(_ label: String, unit: String, value: Binding<Int?>, initial: Int) -> some View {
        HStack {
            Toggle(isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? initial : nil })) {
                Text(value.wrappedValue.map { "\(label) \($0) \(unit)" } ?? "\(label) … \(unit): no limit")
            }
            if let current = value.wrappedValue {
                Stepper("", value: Binding(get: { current }, set: { value.wrappedValue = $0 }), in: 1...100_000).labelsHidden()
            }
        }
    }
}
