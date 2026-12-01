import QalmCore
import SwiftUI

/// The whole dashboard window content (spec 7.1): header, a 72 pt page rail, the page, and a
/// 280 pt inspector, with the status line below.
struct TelemetryRootView: View {
    @Bindable var model: TelemetryModel
    @FocusState private var rootFocused: Bool
    @FocusState private var filterFocused: Bool

    var body: some View {
        NativePanel(
            title: "Telemetry", badge: .system(model.systemState),
            captions: [model.hostCaption, model.uptimeCaption, model.clockCaption].compactMap { $0 }.filter { !$0.isEmpty },
            footer: PanelFooter(context: model.toast ?? model.statusContext, keyHints: Self.keyHints)
        ) {
            HStack(spacing: 0) {
                RailView(model: model)
                Divider()
                VStack(spacing: 0) {
                    filterBar
                    if model.viewMode == .table { MetricTable(model: model) } else { PageView(model: model) }
                }
                if model.inspectorVisible {
                    Divider()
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
        KeyHint(keys: ["⌘", "1-9"], action: "Page"),
        KeyHint(keys: ["↩"], action: "Detail"),
        KeyHint(keys: ["⌘", "C"], action: "Copy"),
        KeyHint(keys: ["⌘", "E"], action: "Export"),
    ]

    private var filterBar: some View {
        HStack(spacing: 8) {
            TextField("Filter metrics", text: Binding(get: { model.filter }, set: { model.setFilter($0) }))
                .textFieldStyle(.roundedBorder)
                .focused($filterFocused)
                .onSubmit { rootFocused = true }
                .accessibilityLabel("Filter metrics by name")
            Picker("View", selection: $model.viewMode) {
                ForEach(TelemetryViewMode.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Instruments or table (⌘T)")
            if model.isFrozen { TagLabel("Frozen", tint: .muted) }
            Text(model.page.title).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, NativeMetrics.padding)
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
            Button("Table") { model.toggleViewMode() }.keyboardShortcut("t", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The 72 pt page rail: thirteen pages as a symbol over a short name, dimmed when a page has
/// nothing to show; the selected page is tinted with the accent colour.
struct RailView: View {
    var model: TelemetryModel

    /// SF Symbol for a page.
    static func systemImage(_ page: TelemetryPage) -> String {
        switch page.category {
        case nil: "gauge.with.dots.needle.50percent"
        case .power?: "battery.75percent"
        case .thermal?: "thermometer.medium"
        case .compute?: "cpu"
        case .memory?: "memorychip"
        case .storage?: "internaldrive"
        case .display?: "display"
        case .audioCapture?: "waveform"
        case .input?: "keyboard"
        case .connectivity?: "network"
        case .peripherals?: "cable.connector"
        case .system?: "laptopcomputer"
        case .security?: "lock.shield"
        }
    }

    /// Short name under the symbol; the full title is the help tag and the VoiceOver label.
    static func shortTitle(_ page: TelemetryPage) -> String {
        switch page.category {
        case nil: "Overview"
        case .power?: "Power"
        case .compute?: "CPU"
        case .audioCapture?: "Audio"
        case .input?: "Input"
        case .peripherals?: "Devices"
        case let c?: c.title
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(TelemetryPage.all) { page in
                    let hasData = model.hasData(page)
                    let selected = model.page == page
                    Button { model.select(page: page) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: Self.systemImage(page))
                                .font(.title3)
                                .frame(height: 22)
                            Text(Self.shortTitle(page))
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .opacity(hasData ? 1 : 0.4)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(Color.clear),
                                    in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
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

    var body: some View {
        ZStack {
            Color.black.opacity(0.2).onTapGesture { model.exportPresented = false }
            VStack(alignment: .leading, spacing: 14) {
                Text("Export snapshot").font(.headline).accessibilityAddTraits(.isHeader)
                Picker("Format", selection: $model.exportOptions.format) {
                    ForEach(SnapshotFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Scope", selection: $model.exportOptions.scope) {
                    ForEach(SnapshotScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Include history (10 min)", isOn: $model.exportOptions.includeHistory).toggleStyle(.checkbox)
                Toggle("Include identifiers (serials, network names, addresses, device names)",
                       isOn: $model.exportOptions.includeIdentifiers).toggleStyle(.checkbox)
                Text("Nothing is uploaded. Copy writes the pasteboard; Save asks where to put the file.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let status = model.exportStatus {
                    Label(status, systemImage: MetricState.caution.symbolName).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Cancel") { model.exportPresented = false }.buttonStyle(.bordered)
                    Spacer()
                    Button("Copy") { Task { await model.runExport(copy: true) } }.buttonStyle(.bordered)
                    Button("Save…") { Task { await model.runExport(copy: false) } }.buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 420)
            .nativeGlass(cornerRadius: NativeMetrics.panelCornerRadius)
            .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
