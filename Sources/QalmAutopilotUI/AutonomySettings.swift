import Foundation
import Observation
import QalmCore
import SwiftUI

// Settings > Autopilot > Autonomy (PRD 8.1, 8.2, 9.9): the default level, the grants table and the
// rate limits. Only these clicks create, change or end a grant.

/// A rate limit the pane edits: its default, range and words.
struct RateLimitRow: Identifiable, Equatable {
    var id: String
    var title: String
    var unit: String
    var builtIn: Int
    var range: ClosedRange<Int>

    static let all: [RateLimitRow] = [
        RateLimitRow(id: "perTask", title: "Outward actions per task", unit: "per task", builtIn: AutopilotRateLimits.outwardPerTask, range: AutopilotRateLimits.outwardPerTaskRange),
        RateLimitRow(id: "perDay", title: "Outward actions per day", unit: "per day", builtIn: AutopilotRateLimits.outwardPerDay, range: AutopilotRateLimits.outwardPerDayRange),
        RateLimitRow(id: "perMinute", title: "Outward actions per minute", unit: "per minute", builtIn: AutopilotRateLimits.outwardPerMinute, range: AutopilotRateLimits.outwardPerMinuteRange),
        RateLimitRow(id: "fileOps", title: "File changes per task", unit: "per task", builtIn: AutopilotRateLimits.fileOpsPerTask, range: AutopilotRateLimits.fileOpsPerTaskRange),
    ]

    /// Lowering is free; raising above the built-in default needs a clear warning.
    func isRaised(_ value: Int) -> Bool { AutopilotRateLimits.isRaised(value, default: builtIn) }

    func warning(for value: Int) -> String? {
        isRaised(value) ? "Higher than the built-in \(builtIn) \(unit). A background task can do more before it stops to ask." : nil
    }
}

/// The words of one row of the grants table.
struct GrantRowText: Equatable {
    var title: String
    var target: String
    var limits: String
    var uses: String
    var lastUsed: String
    var expiry: String
    var expired: Bool

    @MainActor static func make(_ grant: AutonomyGrant, now: Date = Date(), appName: ((String) -> String)? = nil) -> GrantRowText {
        let appName = appName ?? { AutopilotText.appName($0) }
        let c = grant.constraints
        var limits: [String] = []
        switch c.rule {
        case .addresses?: limits.append("to " + (c.recipients ?? []).joined(separator: ", "))
        case .domains?: limits.append("to anyone at " + (c.recipientDomains ?? []).joined(separator: ", "))
        case .contacts?: limits.append("to people in my contacts")
        case .replyToSender?: limits.append("replies only")
        case nil: break
        }
        if let n = c.maxPerDay { limits.append("\(n) a day") }
        if let n = c.maxPerRun { limits.append("\(n) a task") }
        if let n = c.olderThanDays { limits.append("older than \(n) days") }
        if !c.fileTypes.isEmpty { limits.append("types: " + c.fileTypes.joined(separator: ", ")) }
        if let names = c.attachments, !names.isEmpty { limits.append("attachments: " + names.joined(separator: ", ")) }
        else if grant.actionClass == .sendEmail || grant.actionClass == .sendMessage { limits.append("no attachments") }
        if let folders = c.sourceFolders, !folders.isEmpty { limits.append("from " + folders.map(AutopilotText.shortPath).joined(separator: ", ")) }
        let expired = grant.isExpired(at: now)
        let expiry: String
        if let date = c.expiresAt {
            expiry = (expired ? "Expired " : "Expires ") + date.formatted(date: .abbreviated, time: .omitted)
        } else {
            expiry = "No expiry"
        }
        return GrantRowText(
            title: grant.actionClass.title, target: grant.targetText(appName: appName),
            limits: limits.isEmpty ? "No other limits" : limits.joined(separator: ", "),
            uses: grant.uses == 1 ? "Used once" : "Used \(grant.uses) times",
            lastUsed: grant.lastUsedAt.map { "Last used " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never used",
            expiry: expiry, expired: expired)
    }
}

/// The grants table: reads and writes only through `AutopilotControlling`.
@MainActor @Observable final class GrantsListModel {
    private(set) var grants: [AutonomyGrant]
    @ObservationIgnored private let control: any AutopilotControlling

    init(control: any AutopilotControlling) {
        self.control = control
        grants = control.grants
    }

    func refresh() { grants = control.grants }

    /// Why the engine refused, or nil when saved.
    @discardableResult func save(_ grant: AutonomyGrant) -> String? {
        let reason = control.saveGrant(grant)
        refresh()
        return reason
    }

    func revoke(_ id: String) {
        control.revokeGrant(id: id)
        refresh()
    }

    /// Ends a grant now but keeps its row and its use count.
    @discardableResult func expireNow(_ grant: AutonomyGrant, now: Date = Date()) -> String? {
        var copy = grant
        copy.constraints.expiresAt = now
        return save(copy)
    }
}

/// The Autonomy and Rate limits sections of the Autopilot pane.
struct AutonomySections: View {
    @Bindable var model: AutopilotSettingsModel
    @State var grants: GrantsListModel
    @State private var editing: GrantEdit?
    @State private var revoking: AutonomyGrant?
    @State private var refusal: String?
    @State private var pendingRaise: (RateLimitRow, Int)?

    private struct GrantEdit: Identifiable {
        let id = UUID()
        var grant: AutonomyGrant?
    }

    var body: some View {
        Group {
            Section {
                Picker("Default level", selection: $model.autonomyLevel) {
                    ForEach(AutonomyLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(model.autonomyLevel.explanation).font(.callout).foregroundStyle(.secondary)
                if model.autonomyLevel == .suggest {
                    Text("Suggest refuses every change for now and says previews come later.")
                        .font(.callout).foregroundStyle(MetricState.caution.color)
                }
            } header: {
                Text("Autonomy")
            } footer: {
                Text("A task can use a different level from its plan card. Purchases, secrets and schedules always ask, at every level.")
            }
            Section {
                ForEach(grants.grants) { grant in grantRow(grant) }
                if grants.grants.isEmpty { Text("No grants. A background task asks every time.").foregroundStyle(.secondary) }
                Button("Add…") { editing = GrantEdit(grant: nil) }
                if let refusal { Text(refusal).font(.callout).foregroundStyle(MetricState.warning.color) }
            } header: {
                Text("Grants")
            } footer: {
                Text("A grant lets a background task do one kind of thing without asking, only where it matches. Grants apply at the level “Use my grants”.")
            }
            Section {
                ForEach(RateLimitRow.all) { row in
                    let value = model.rateLimit(row.id)
                    Stepper("\(row.title): \(value)", value: Binding(get: { value }, set: { new in
                        if row.isRaised(new), !row.isRaised(value) { pendingRaise = (row, new) } else { model.setRateLimit(row.id, new) }
                    }), in: row.range)
                    if let warning = row.warning(for: value) {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(MetricState.caution.color)
                    }
                }
                Button("Reset to the built-in limits") { model.resetRateLimits() }
                    .disabled(!model.anyRateLimitChanged)
            } header: {
                Text("Rate limits")
            } footer: {
                Text("These apply even with grants. Lowering a limit is always fine; raising one asks you to confirm.")
            }
        }
        .sheet(item: $editing) { edit in
            GrantSheet(grant: edit.grant, onSave: { grant in
                let reason = grants.save(grant)
                refusal = reason
                if reason == nil { editing = nil }
                return reason
            }, onCancel: { editing = nil })
        }
        .alert("Revoke this grant?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { grant in
            Button("Revoke", role: .destructive) { grants.revoke(grant.id); revoking = nil }
            Button("Cancel", role: .cancel) { revoking = nil }
        } message: { grant in
            Text("A background task will ask again before: \(grant.summary(appName: { AutopilotText.appName($0) })).")
        }
        .alert("Raise this limit?", isPresented: Binding(get: { pendingRaise != nil }, set: { if !$0 { pendingRaise = nil } }), presenting: pendingRaise?.0) { row in
            Button("Raise") { if let (row, value) = pendingRaise { model.setRateLimit(row.id, value) }; pendingRaise = nil }
            Button("Cancel", role: .cancel) { pendingRaise = nil }
        } message: { row in
            Text("The built-in limit is \(row.builtIn) \(row.unit). A higher limit lets a mistaken or manipulated task do more before it stops.")
        }
        .onAppear { grants.refresh() }
    }

    private func grantRow(_ grant: AutonomyGrant) -> some View {
        let text = GrantRowText.make(grant)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(text.title): \(text.target)").fontWeight(.medium)
                if text.expired { GlyphTag("Expired", tint: .caution, glyph: "▲") }
                Spacer()
                Button("Edit…") { editing = GrantEdit(grant: grant) }
                Button("Expire now") { refusal = grants.expireNow(grant) }.disabled(text.expired)
                Button("Revoke") { revoking = grant }
            }
            Text(text.limits).font(.callout).foregroundStyle(.secondary)
            Text("\(text.uses). \(text.lastUsed). \(text.expiry).").font(.caption).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}
