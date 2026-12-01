import AppKit
import Observation
import QalmCore
import SwiftUI

/// The live cheat sheet: rebuilt from the hotkey registry whenever a hotkey's state changes.
/// With `showsChanges`, each row also carries its v1 key when that differs (the v2 notice).
@MainActor @Observable final class CheatSheetModel {
    private(set) var sheet: CheatSheet
    @ObservationIgnored private let hotkeys: any HotkeyRegistering
    @ObservationIgnored private let v1Defaults: [String: KeyCombo]?
    @ObservationIgnored private var token: ObservationToken?

    init(hotkeys: any HotkeyRegistering, showsChanges: Bool = false) {
        self.hotkeys = hotkeys
        v1Defaults = showsChanges ? HotkeyPreset.v1Defaults : nil
        sheet = CheatSheet.make(hotkeys.all, v1Defaults: v1Defaults)
        token = hotkeys.observeStates { [weak self] _, _ in self?.reload() }
    }

    var showsChanges: Bool { v1Defaults != nil }

    func reload() {
        let next = CheatSheet.make(hotkeys.all, v1Defaults: v1Defaults)
        if next != sheet { sheet = next }
    }
}

/// The cheat sheet (spec 2.7): a large `⌃ ⌥ +` header, the arrow cluster with the four snap
/// targets as miniature screens, one row per bound hotkey with its state (a conflict in the
/// caution colour with its reason), and the hotkeys without a key, found in the command bar.
/// Used by the panel, onboarding step 5 and the v2 notice.
struct CheatSheetView: View {
    let model: CheatSheetModel
    /// Two columns of rows (the 520 pt panel); one column with a "was" column in the notice.
    var columns = 2

    private var sheet: CheatSheet { model.sheet }

    var body: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.cardGap) {
            HStack(alignment: .center, spacing: HUDMetrics.cardGap) {
                CheatSheetPrefix()
                Spacer(minLength: HUDMetrics.grid)
                CheatSheetArrowCluster(sheet: sheet)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: HUDMetrics.cardGap, alignment: .top),
                                     count: max(columns, 1)),
                      alignment: .leading, spacing: HUDMetrics.grid * 1.5) {
                ForEach(sheet.bound) { row in
                    CheatSheetRowView(row: row, showsPrevious: model.showsChanges)
                }
            }
            if !sheet.unbound.isEmpty {
                CheatSheetUnboundList(rows: sheet.unbound, showsPrevious: model.showsChanges)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `⌃ ⌥ +` in large keycaps: the one rule to learn.
private struct CheatSheetPrefix: View {
    var body: some View {
        HStack(spacing: HUDMetrics.grid * 1.5) {
            HUDKeycap("⌃").scaleEffect(1.5).padding(.horizontal, HUDMetrics.grid)
            HUDKeycap("⌥").scaleEffect(1.5).padding(.horizontal, HUDMetrics.grid)
            Text("+")
                .font(HUDFont.hero)
                .foregroundStyle(HUDColor.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hold ⌃⌥, press one key.")
                    .font(HUDFont.title)
                    .foregroundStyle(HUDColor.textPrimary)
                Text("Every shortcut can be changed in Settings › Shortcuts.")
                    .font(HUDFont.micro)
                    .foregroundStyle(HUDColor.textTertiary)
            }
        }
        .padding(.vertical, HUDMetrics.grid)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold Control and Option, then press one key.")
    }
}

/// The four snap keys as a keyboard arrow cluster, each with a miniature screen showing where the
/// window goes. A target without a key is drawn faint.
private struct CheatSheetArrowCluster: View {
    let sheet: CheatSheet

    var body: some View {
        let ids = CheatSheet.snapTargets
        VStack(spacing: HUDMetrics.grid) {
            cell(ids[1], edge: .top)
            HStack(spacing: HUDMetrics.grid) {
                cell(ids[0], edge: .leading)
                cell(ids[3], edge: .bottom)
                cell(ids[2], edge: .trailing)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func cell(_ id: HotkeyID, edge: Edge) -> some View {
        let row = sheet.row(id)
        let key = row?.keycaps.last
        return VStack(spacing: 2) {
            CheatSheetMiniScreen(edge: edge)
            HUDKeycap(key ?? "–", compact: true)
        }
        .opacity(key == nil ? 0.4 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((row?.title ?? id.rawValue) + ": " + (row?.keycaps.map(HUDKeycap.spoken).joined(separator: " ") ?? "no shortcut"))
    }
}

/// A 28 × 18 pt screen with the half a snap fills.
private struct CheatSheetMiniScreen: View {
    let edge: Edge
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let width: CGFloat = 28, height: CGFloat = 18
        let horizontal = edge == .leading || edge == .trailing
        let alignment: Alignment = switch edge {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.grid * 0.75, style: .continuous)
        ZStack(alignment: alignment) {
            shape.fill(HUDColor.inset)
            Rectangle()
                .fill(HUDColor.accent.opacity(0.55))
                .frame(width: horizontal ? width / 2 : width, height: horizontal ? height : height / 2)
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        .accessibilityHidden(true)
    }
}

/// One bound hotkey: keycaps, title, and its state when it is not simply active.
struct CheatSheetRowView: View {
    let row: CheatSheet.Row
    var showsPrevious = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HUDMetrics.grid * 2) {
            HStack(spacing: 2) {
                ForEach(Array(row.keycaps.enumerated()), id: \.offset) { _, cap in HUDKeycap(cap, compact: true) }
            }
            .frame(minWidth: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(HUDFont.prose)
                    .foregroundStyle(row.status == .featureOff ? HUDColor.textTertiary : HUDColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.title)
                if let note = Self.note(for: row.status) {
                    Text(note.text)
                        .font(HUDFont.micro)
                        .foregroundStyle(note.caution ? HUDColor.caution : HUDColor.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsPrevious, let previous = row.previous {
                    Text("was " + CheatSheet.keycaps(for: previous).joined())
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// A conflict carries the ▲ glyph as well as the caution colour (state is never colour alone).
    static func note(for status: CheatSheet.Row.Status) -> (text: String, caution: Bool)? {
        switch status {
        case .active: nil
        case .suspended: ("paused while an excluded app is in front", false)
        case .featureOff: ("feature is off", false)
        case .conflict(let reason): ("▲ " + reason, true)
        }
    }
}

/// "No shortcut, find in the command bar": the hotkeys without a key, as one wrapped line.
private struct CheatSheetUnboundList: View {
    let rows: [CheatSheet.Row]
    let showsPrevious: Bool
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(height: HUDMetrics.hairline)
            Text(HUDFormat.label("No shortcut · find in the command bar"))
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            if showsPrevious {
                ForEach(rows) { row in
                    HStack(spacing: HUDMetrics.grid * 2) {
                        Text(row.title).font(HUDFont.prose).foregroundStyle(HUDColor.textPrimary)
                        if let previous = row.previous {
                            Text("was " + CheatSheet.keycaps(for: previous).joined() + ", now no shortcut")
                                .font(HUDFont.micro)
                                .foregroundStyle(HUDColor.textSecondary)
                        }
                    }
                }
            } else {
                Text(rows.map(\.title).joined(separator: " · "))
                    .font(HUDFont.prose)
                    .foregroundStyle(HUDColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The cheat sheet panel's content: `qalm · shortcuts`, the sheet, and a status line.
struct CheatSheetPanelView: View {
    let model: CheatSheetModel
    let close: () -> Void

    var body: some View {
        let sheet = model.sheet
        HUDPanel(title: "Shortcuts",
                 status: HUDStatusLine(context: "\(sheet.bound.count) keys · \(sheet.unbound.count) in the command bar"
                                           + (sheet.conflictCount > 0 ? " · \(sheet.conflictCount) in conflict" : ""),
                                       keyHints: [HUDKeyHint(keys: ["esc"], action: "close")])) {
            ScrollView {
                CheatSheetView(model: model)
                    .padding(HUDMetrics.panelMargin)
            }
        }
        .background {
            // Esc closes even when no control has focus.
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

/// Owns the cheat sheet panel (spec 2.7): 520 × 420 pt, closes on Esc or a click outside. The
/// SwiftUI tree and its registry observer are released when it closes.
@MainActor final class CheatSheetController {
    static let size = NSSize(width: 520, height: 420)

    private let context: AppContext
    private var panel: FloatingPanel?

    init(context: AppContext) {
        self.context = context
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        if let panel, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = self.panel ?? FloatingPanel(size: Self.size)
        panel.onClose = { [weak panel] in panel?.setContent(nil as EmptyView?) }
        let model = CheatSheetModel(hotkeys: context.hotkeys)
        panel.setContent(CheatSheetPanelView(model: model, close: { [weak panel] in panel?.close() })
            .hudEnvironment(context.hud))
        self.panel = panel
        panel.show(.centeredOnMouseScreen)
    }

    func close() {
        panel?.close()
    }
}
