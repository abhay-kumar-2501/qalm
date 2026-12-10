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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                CheatSheetPrefix()
                Spacer(minLength: 8)
                CheatSheetArrowCluster(sheet: sheet)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                     count: max(columns, 1)),
                      alignment: .leading, spacing: 12) {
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

/// `⌃⌥ +` in large glyph text: the one rule to learn.
private struct CheatSheetPrefix: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("⌃⌥ +")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hold ⌃⌥, press one key.")
                    .font(.headline)
                Text("Every shortcut can be changed in Settings › Shortcuts.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 8)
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
        VStack(spacing: 8) {
            cell(ids[1], edge: .top)
            HStack(spacing: 8) {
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
            ShortcutText(key ?? "–").font(.caption)
        }
        .opacity(key == nil ? 0.4 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((row?.title ?? id.rawValue) + ": " + (row?.keycaps.map(ShortcutText.spoken).joined(separator: " ") ?? "no shortcut"))
    }
}

/// A 28 × 18 pt screen with the half a snap fills.
private struct CheatSheetMiniScreen: View {
    let edge: Edge
    var body: some View {
        let width: CGFloat = 28, height: CGFloat = 18
        let horizontal = edge == .leading || edge == .trailing
        let alignment: Alignment = switch edge {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack(alignment: alignment) {
            shape.fill(.quaternary)
            Rectangle()
                .fill(Color.accentColor.opacity(0.55))
                .frame(width: horizontal ? width / 2 : width, height: horizontal ? height : height / 2)
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// One bound hotkey: keycaps, title, and its state when it is not simply active.
struct CheatSheetRowView: View {
    let row: CheatSheet.Row
    var showsPrevious = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            ShortcutText(row.keycaps)
            .frame(minWidth: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.body)
                    .foregroundStyle(row.status == .featureOff ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.title)
                if let note = Self.note(for: row.status) {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(note.caution ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsPrevious, let previous = row.previous {
                    Text("was " + CheatSheet.keycaps(for: previous).joined())
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        case .suspended: ("paused while another app is in front", false)
        case .featureOff: ("feature is off", false)
        case .conflict(let reason): ("▲ " + reason, true)
        }
    }
}

/// "No shortcut, find in the command bar": the hotkeys without a key, as one wrapped line.
private struct CheatSheetUnboundList: View {
    let rows: [CheatSheet.Row]
    let showsPrevious: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Open from the menu bar or type in the command bar")
                .font(.headline)
            if showsPrevious {
                ForEach(rows) { row in
                    HStack(spacing: 16) {
                        Text(row.title).font(.body)
                        if let previous = row.previous {
                            Text("was " + CheatSheet.keycaps(for: previous).joined() + ", now no shortcut")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.title).font(.body)
                        Spacer(minLength: 8)
                        Text(row.howToOpen)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// The cheat sheet panel's content: the sheet, "Edit in Settings", and a status line.
struct CheatSheetPanelView: View {
    let model: CheatSheetModel
    let close: () -> Void
    /// Opens Settings › Shortcuts, where the keys are changed.
    let editInSettings: () -> Void

    var body: some View {
        let sheet = model.sheet
        NativePanel(title: CheatSheetController.title,
                    footer: PanelFooter(context: "\(sheet.bound.count) keys · \(sheet.unbound.count) in the command bar"
                                            + (sheet.conflictCount > 0 ? " · \(sheet.conflictCount) in conflict" : ""),
                                        keyHints: [KeyHint(keys: ["⎋"], action: "Close")]),
                    onClose: close) {
            VStack(spacing: 0) {
                ScrollView {
                    CheatSheetView(model: model)
                        .padding(16)
                }
                HStack {
                    Spacer()
                    Button("Edit in Settings…", action: editInSettings)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }
}

/// Owns the cheat sheet panel (spec 2.7): 520 × 420 pt, closes on Esc or a click outside. The
/// SwiftUI tree and its registry observer are released when it closes.
@MainActor final class CheatSheetController {
    static let size = NSSize(width: 520, height: 420)
    /// The panel and its menu bar item. "Keyboard Shortcuts", so it is never mixed up with the
    /// Shortcuts pane in Settings, where the keys are changed.
    static let title = "Keyboard Shortcuts"

    private let context: AppContext
    private var panel: FloatingPanel?

    init(context: AppContext) {
        self.context = context
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// The hotkey: closes the way a user does (fade, focus back to their app) when they are looking
    /// at it, and brings it forward when it is behind something.
    func toggle() {
        if let panel, panel.isVisible { panel.toggle() } else { show() }
    }

    func show() {
        if let panel, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = self.panel ?? FloatingPanel(size: Self.size, title: Self.title)
        panel.onClose = { [weak panel] in panel?.setContent(nil as EmptyView?) }
        let model = CheatSheetModel(hotkeys: context.hotkeys)
        let context = self.context
        panel.setContent(CheatSheetPanelView(
            model: model,
            close: { [weak panel] in panel?.dismiss() },
            editInSettings: { [weak panel] in
                panel?.dismiss()
                context.navigator.openSettings(.shortcuts)
            }))
        self.panel = panel
        panel.show(.centeredOnMouseScreen)
    }

    func close() {
        panel?.close()
    }
}
