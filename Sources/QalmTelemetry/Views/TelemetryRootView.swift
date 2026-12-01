import QalmCore
import SwiftUI

/// The whole dashboard window content (spec 7.1): header, a 72 pt page rail, the page, and a
/// 280 pt inspector, with the status line below.
struct TelemetryRootView: View {
    @Bindable var model: TelemetryModel
    @FocusState private var rootFocused: Bool
    @FocusState private var filterFocused: Bool
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        HUDPanel(
            title: "Telemetry", stateChip: .system(model.systemState),
            captions: [model.hostCaption, model.uptimeCaption, model.clockCaption].compactMap { $0 }.filter { !$0.isEmpty },
            status: HUDStatusLine(context: model.toast ?? model.statusContext, keyHints: Self.keyHints),
            showsGrid: true
        ) {
            HStack(spacing: 0) {
                RailView(model: model)
                divider
                VStack(spacing: 0) {
                    filterBar
                    PageView(model: model)
                }
                if model.inspectorVisible {
                    divider
                    InspectorView(model: model)
                }
            }
            .overlay {
                if model.exportPresented { ExportOverlay(model: model) }
            }
        }
        .background { shortcuts }
        .focusable()
        .focused($rootFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) { handleSpace() }
        .onKeyPress(.leftArrow) { arrow(.left) }
        .onKeyPress(.rightArrow) { arrow(.right) }
        .onKeyPress(.upArrow) { arrow(.up) }
        .onKeyPress(.downArrow) { arrow(.down) }
        .onKeyPress(.return) { model.focusInspector(); return .handled }
        .onExitCommand { escape() }
        .onAppear {
            rootFocused = true
            model.focusFilter = { filterFocused = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Telemetry dashboard")
    }

    static let keyHints = [
        HUDKeyHint(keys: ["⌘", "1-9"], action: "page"),
        HUDKeyHint(keys: ["↩"], action: "detail"),
        HUDKeyHint(keys: ["⌘", "C"], action: "copy"),
        HUDKeyHint(keys: ["⌘", "E"], action: "export"),
    ]

    private var divider: some View {
        Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(width: HUDMetrics.hairline)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            TextField("Filter metrics", text: Binding(get: { model.filter }, set: { model.setFilter($0) }))
                .textFieldStyle(.hud)
                .focused($filterFocused)
                .onSubmit { rootFocused = true }
                .accessibilityLabel("Filter metrics by name")
            if model.isFrozen { HUDChip("Frozen", tint: .caution) }
            Text(model.page.title).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .padding(.top, 8)
    }

    // MARK: Keys

    private func handleSpace() -> KeyPress.Result {
        guard !filterFocused else { return .ignored }
        model.toggleFreeze()
        return .handled
    }

    private func arrow(_ direction: Reticle.Direction) -> KeyPress.Result {
        guard !filterFocused else { return .ignored }
        model.moveReticle(direction)
        return .handled
    }

    /// Esc: closes the export sheet first, then clears the filter, then closes the panel.
    private func escape() {
        if model.exportPresented { model.exportPresented = false }
        else if model.isFiltering { model.setFilter(""); rootFocused = true }
        else { model.close() }
    }

    /// Hidden buttons carry the ⌘ shortcuts (spec 7.4).
    private var shortcuts: some View {
        Group {
            ForEach(1...9, id: \.self) { n in
                Button("Page \(n)") { model.selectPage(number: n) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
            }
            Button("Previous page") { model.stepPage(-1) }.keyboardShortcut("[", modifiers: .command)
            Button("Next page") { model.stepPage(1) }.keyboardShortcut("]", modifiers: .command)
            Button("Copy value") { model.copyFocusedValue() }.keyboardShortcut("c", modifiers: .command)
            Button("Copy JSON") { model.copyFocusedJSON() }.keyboardShortcut("c", modifiers: [.command, .option])
            Button("Filter") { model.focusFilter() }.keyboardShortcut("f", modifiers: .command)
            Button("Export") { model.exportPresented = true }.keyboardShortcut("e", modifiers: .command)
            Button("Inspector") { model.toggleInspector() }.keyboardShortcut("i", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The 72 pt page rail: thirteen codes, dimmed when a page has nothing to show.
struct RailView: View {
    var model: TelemetryModel

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(TelemetryPage.all) { page in
                    let hasData = model.hasData(page)
                    Button { model.select(page: page) } label: {
                        Text(page.code)
                            .font(HUDFont.label).tracking(HUDFont.labelTracking)
                            .foregroundStyle(model.page == page ? HUDColor.accent : HUDColor.textSecondary)
                            .opacity(hasData ? 1 : 0.4)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .padding(.vertical, 2)
                            .background(model.page == page ? HUDColor.raised : Color.clear)
                            .hudFocusBorder(model.page == page, radius: HUDMetrics.radiusChip)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(page.title)
                    .accessibilityLabel(page.title)
                    .accessibilityHint(hasData ? "" : "No metrics available")
                    .accessibilityAddTraits(model.page == page ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
        }
        .frame(width: 72)
        .scrollIndicators(.hidden)
    }
}

/// The export sheet (spec 7.5), drawn as an overlay so it works in the non-activating panel.
struct ExportOverlay: View {
    @Bindable var model: TelemetryModel
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        ZStack {
            HUDColor.void.opacity(0.55).onTapGesture { model.exportPresented = false }
            VStack(alignment: .leading, spacing: 14) {
                Text(HUDFormat.label("Export snapshot")).font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textPrimary).accessibilityAddTraits(.isHeader)
                Picker("Format", selection: $model.exportOptions.format) {
                    ForEach(SnapshotFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Scope", selection: $model.exportOptions.scope) {
                    ForEach(SnapshotScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Include history (10 min)", isOn: $model.exportOptions.includeHistory).toggleStyle(.hud)
                Toggle("Include identifiers (serials, network names, addresses, device names)",
                       isOn: $model.exportOptions.includeIdentifiers).toggleStyle(.hud)
                Text("Nothing is uploaded. Copy writes the pasteboard; Save asks where to put the file.")
                    .font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                if let status = model.exportStatus {
                    Text(status).font(HUDFont.micro).foregroundStyle(HUDColor.caution)
                }
                HStack {
                    Button("Cancel") { model.exportPresented = false }.buttonStyle(.hudSecondary)
                    Spacer()
                    Button("Copy") { Task { await model.runExport(copy: true) } }.buttonStyle(.hudSecondary)
                    Button("Save…") { Task { await model.runExport(copy: false) } }.buttonStyle(.hudPrimary)
                }
            }
            .font(HUDFont.body)
            .padding(16)
            .frame(width: 420)
            .background(HUDColor.panel, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
