import AppKit
import Observation
import QalmCore
import SwiftUI

/// Backs the readout part of Settings > Island & Menu Bar. Reads and writes the settings store
/// and follows changes made elsewhere (the catalogue as well). While the section is on screen
/// it follows the shown metrics at `.passive` (no timer of its own) to keep the preview live.
@MainActor @Observable final class ReadoutSettingsModel {
    private(set) var enabled: Bool
    private(set) var compact: Bool
    private(set) var colorByState: Bool
    private(set) var stored: [ReadoutPin]
    private(set) var styles: [String: String]
    private(set) var catalog: [MetricDescriptor] = []
    /// The cells the menu bar would draw at full width, refreshed on every change.
    private(set) var previewCells: [ReadoutCellSpec] = []

    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private var tokens: [ObservationToken] = []
    @ObservationIgnored private var valuesToken: ObservationToken?

    init(context: AppContext) {
        self.context = context
        let settings = context.settings
        enabled = settings.get(.islandReadoutEnabled)
        compact = settings.get(.readoutCompact)
        colorByState = settings.get(.readoutColorByState)
        stored = settings.get(.readoutPinnedFields)
        styles = settings.get(.readoutCellStyles)
        reloadCatalog()
        tokens = [
            settings.observe(.islandReadoutEnabled) { [weak self] in self?.enabled = $0 },
            settings.observe(.readoutCompact) { [weak self] in self?.compact = $0; self?.refreshPreview() },
            settings.observe(.readoutColorByState) { [weak self] in self?.colorByState = $0; self?.refreshPreview() },
            settings.observe(.readoutPinnedFields) { [weak self] in self?.stored = $0; self?.refollow() },
            settings.observe(.readoutCellStyles) { [weak self] in self?.styles = $0; self?.refollow() },
            context.sensors.observeCatalog { [weak self] in self?.reloadCatalog() },
        ]
        refollow()
    }

    private func reloadCatalog() {
        catalog = context.sensors.catalog
        refollow()
    }

    /// Re-subscribes the preview to the shown metrics at `.passive` and redraws it.
    private func refollow() {
        valuesToken = nil
        let ids = ReadoutCellSource.ids(for: fields, styles: styles)
        if !ids.isEmpty {
            valuesToken = context.sensors.subscribe(ids.union([ReadoutDefaults.isCharging]), demand: .passive) { [weak self] _ in
                self?.refreshPreview()
            }
        }
        refreshPreview()
    }

    func refreshPreview() {
        previewCells = ReadoutCellSource.cells(hub: context.sensors, fields: fields, styles: styles, compact: compact,
                                               colorByState: colorByState, level: .full, now: Date())
    }

    /// With sensors off the catalogue is empty and there is nothing to pick.
    var sensorsOff: Bool { catalog.isEmpty }

    /// The list shown: the stored fields, or the defaults while none are stored.
    var fields: [ReadoutPin] {
        ReadoutDefaults.effectiveFields(stored: stored, available: Set(catalog.map(\.id)))
    }

    var usesDefaults: Bool { stored.isEmpty }
    var canAdd: Bool { fields.count < ReadoutDefaults.maxFields }

    func title(of metric: MetricID) -> String {
        catalog.first { $0.id == metric }?.title ?? metric.rawValue
    }

    /// The stored style of a field (`value` when none).
    func style(of metric: MetricID) -> ReadoutCellStyle { ReadoutCellStyle.stored(metric, in: styles) }

    /// The styles that can draw a metric, `value` first. A stored style no longer valid is
    /// listed too, so the picker never shows an empty selection.
    func validStyles(for metric: MetricID) -> [ReadoutCellStyle] {
        guard let descriptor = context.sensors.descriptor(metric) else { return [.value] }
        var list = ReadoutCellStyle.valid(for: descriptor, latest: context.sensors.latest(metric)?.value,
                                          available: Set(catalog.map(\.id)))
        let current = style(of: metric)
        if !list.contains(current) { list.append(current) }
        return list
    }

    /// Numeric, not-yet-chosen metrics grouped by category, in page order.
    var addable: [(category: MetricCategory, metrics: [MetricDescriptor])] {
        let chosen = Set(fields.map(\.metric))
        let numeric = catalog.filter {
            !chosen.contains($0.id) && ReadoutDefaults.isNumeric($0, latest: context.sensors.latest($0.id)?.value)
        }
        return MetricCategory.allCases.compactMap { category in
            let metrics = numeric.filter { $0.category == category }.sorted { $0.title < $1.title }
            return metrics.isEmpty ? nil : (category, metrics)
        }
    }

    // MARK: Edits

    func setEnabled(_ value: Bool) { context.settings.set(.islandReadoutEnabled, value) }
    func setCompact(_ value: Bool) { context.settings.set(.readoutCompact, value) }
    func setColorByState(_ value: Bool) { context.settings.set(.readoutColorByState, value) }

    func add(_ metric: MetricID) { commit(ReadoutFieldList.adding(metric, to: fields)) }
    func remove(at index: Int) { if fields.count > 1 { commit(ReadoutFieldList.removing(at: index, from: fields)) } }
    func move(at index: Int, by offset: Int) { commit(ReadoutFieldList.moving(at: index, by: offset, in: fields)) }
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        commit(ReadoutFieldList.moving(fromOffsets: source, toOffset: destination, in: fields))
    }
    func setFormat(_ format: ReadoutPin.Format, at index: Int) { commit(ReadoutFieldList.setting(format, at: index, in: fields)) }
    func setStyle(_ style: ReadoutCellStyle, for metric: MetricID) {
        let next = ReadoutCellStyle.setting(style, for: metric, in: styles)
        if next != styles { context.settings.set(.readoutCellStyles, next) }
    }
    func resetToDefaults() {
        context.settings.set(.readoutPinnedFields, [])
        context.settings.set(.readoutCellStyles, [:])
    }

    func openSensorsSettings() { context.navigator.openSettings(.sensors) }

    private func commit(_ list: [ReadoutPin]) {
        guard list != fields else { return }
        context.settings.set(.readoutPinnedFields, list)
    }
}

/// The readout controls as native rows for the grouped `Form` section "Menu bar readout"
/// (telemetry spec 8.5): live preview, on/off, the ordered fields with style and mark, Compact
/// and colour by state.
struct ReadoutSettingsSection: View {
    @State private var model: ReadoutSettingsModel

    init(context: AppContext) {
        _model = State(initialValue: ReadoutSettingsModel(context: context))
    }

    var body: some View {
        Group {
            if model.enabled, !model.sensorsOff {
                ReadoutPreviewStrip(cells: model.previewCells)
            }
            Toggle("Show readouts in the menu bar", isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }))

            if model.sensorsOff {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sensors are off. Turn them on in the Sensors pane to choose readout fields.")
                        .foregroundStyle(.secondary)
                    Button("Open Sensors settings") { model.openSensorsSettings() }
                }
            } else {
                fieldRows
                HStack(spacing: 8) {
                    addMenu
                    Text("\(model.fields.count) of \(ReadoutDefaults.maxFields)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    if !model.usesDefaults || !model.styles.isEmpty {
                        Button("Reset to defaults") { model.resetToDefaults() }
                    }
                }
                Toggle(isOn: Binding(get: { model.compact }, set: { model.setCompact($0) })) {
                    Text("Compact")
                    Text("No space between a value and its unit.")
                }
                Toggle(isOn: Binding(get: { model.colorByState }, set: { model.setColorByState($0) })) {
                    Text("Colour by state")
                    Text("Orange at caution and red at warning, with a warning mark. Otherwise the readout takes the menu bar's own colour.")
                }
            }
        }
    }

    private var fieldRows: some View {
        let fields = model.fields
        return ForEach(Array(fields.enumerated()), id: \.element.metric) { index, field in
            HStack(spacing: 8) {
                Text(model.title(of: field.metric)).lineLimit(1)
                Spacer(minLength: 8)
                Picker("Style", selection: Binding(get: { model.style(of: field.metric) },
                                                   set: { model.setStyle($0, for: field.metric) })) {
                    ForEach(model.validStyles(for: field.metric), id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Style of \(model.title(of: field.metric))")
                Picker("Mark", selection: Binding(get: { field.format }, set: { model.setFormat($0, at: index) })) {
                    ForEach(ReadoutPin.Format.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Mark of \(model.title(of: field.metric))")
                Button { model.remove(at: index) } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .disabled(fields.count <= 1)
                .help("Remove")
                .accessibilityLabel("Remove \(model.title(of: field.metric))")
            }
            .contextMenu {
                Button("Move up") { model.move(at: index, by: -1) }.disabled(index == 0)
                Button("Move down") { model.move(at: index, by: 1) }.disabled(index == fields.count - 1)
            }
        }
        .onMove { model.move(fromOffsets: $0, toOffset: $1) }
    }

    private var addMenu: some View {
        Menu("Add field") {
            ForEach(model.addable, id: \.category) { group in
                Menu(group.category.title) {
                    ForEach(group.metrics) { descriptor in
                        Button(descriptor.title) { model.add(descriptor.id) }
                    }
                }
            }
        }
        .fixedSize()
        .disabled(!model.canAdd || model.addable.isEmpty)
    }
}

/// A 28 pt strip drawing `ReadoutImage` for the current configuration on a faux menu bar
/// capsule, in the window's appearance.
struct ReadoutPreviewStrip: View {
    var cells: [ReadoutCellSpec]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        let image = ReadoutImage.image(cells, appearance: appearance)
        let template = image.isTemplate
        HStack {
            Spacer()
            Image(nsImage: image)
                .renderingMode(template ? .template : .original)
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(.quaternary, in: Capsule())
            Spacer()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview")
    }
}
