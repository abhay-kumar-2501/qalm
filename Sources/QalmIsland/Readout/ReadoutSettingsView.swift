import Observation
import QalmCore
import SwiftUI

/// Backs the readout part of Settings > Island & Menu Bar. Reads and writes the settings store
/// and follows changes made elsewhere (the catalogue as well).
@MainActor @Observable final class ReadoutSettingsModel {
    private(set) var enabled: Bool
    private(set) var compact: Bool
    private(set) var colorByState: Bool
    private(set) var stored: [ReadoutPin]
    private(set) var catalog: [MetricDescriptor] = []

    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private var tokens: [ObservationToken] = []

    init(context: AppContext) {
        self.context = context
        let settings = context.settings
        enabled = settings.get(.islandReadoutEnabled)
        compact = settings.get(.readoutCompact)
        colorByState = settings.get(.readoutColorByState)
        stored = settings.get(.readoutPinnedFields)
        reloadCatalog()
        tokens = [
            settings.observe(.islandReadoutEnabled) { [weak self] in self?.enabled = $0 },
            settings.observe(.readoutCompact) { [weak self] in self?.compact = $0 },
            settings.observe(.readoutColorByState) { [weak self] in self?.colorByState = $0 },
            settings.observe(.readoutPinnedFields) { [weak self] in self?.stored = $0 },
            context.sensors.observeCatalog { [weak self] in self?.reloadCatalog() },
        ]
    }

    private func reloadCatalog() {
        catalog = context.sensors.catalog
    }

    /// With sensors off the catalogue is empty and there is nothing to pick.
    var sensorsOff: Bool { catalog.isEmpty }

    /// The field list and options apply only while the readout is on (V9): dimmed otherwise.
    var optionsEnabled: Bool { enabled }

    /// The list shown: the stored fields, or the defaults while none are stored.
    var fields: [ReadoutPin] {
        ReadoutDefaults.effectiveFields(stored: stored, available: Set(catalog.map(\.id)))
    }

    var usesDefaults: Bool { stored.isEmpty }
    var canAdd: Bool { fields.count < ReadoutDefaults.maxFields }

    func title(of metric: MetricID) -> String {
        catalog.first { $0.id == metric }?.title ?? metric.rawValue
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
    func setFormat(_ format: ReadoutPin.Format, at index: Int) { commit(ReadoutFieldList.setting(format, at: index, in: fields)) }
    func resetToDefaults() { context.settings.set(.readoutPinnedFields, []) }

    private func commit(_ list: [ReadoutPin]) {
        guard list != fields else { return }
        context.settings.set(.readoutPinnedFields, list)
    }
}

/// Text of the readout controls, in one place so it can be checked (American English).
enum ReadoutSettingsCopy {
    static let header = "Menu bar readout"
    static let showToggle = "Show the readout in the menu bar"
    static let compactToggle = "Compact"
    static let colorToggle = "Color by state"
    /// What the two options do, under the section (not in parentheses in the toggles).
    static let footer = "Compact leaves out the space before each unit. Color by state shows a caution value in orange and a warning value in red."
    static let sensorsOff = "Sensors are off. Turn them on in the Sensors pane to choose readout fields."
}

/// The readout controls: on/off, the ordered field list with formats, Compact and color by state.
/// The rows of a native Settings section (the caller supplies the section and its header): plain
/// `Toggle`, `Picker`, `Button` and `LabeledContent`, no custom chrome.
struct ReadoutSettingsSection: View {
    @State private var model: ReadoutSettingsModel

    init(context: AppContext) {
        _model = State(initialValue: ReadoutSettingsModel(context: context))
    }

    var body: some View {
        // Rows only: Settings > Island already puts them in its "Menu bar readout" section, so a
        // Section here would draw that header twice.
        Group {
            Toggle(ReadoutSettingsCopy.showToggle, isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }))

            if model.sensorsOff {
                Text(ReadoutSettingsCopy.sensorsOff)
                    .foregroundStyle(.secondary)
            } else {
                // Everything under the switch applies only while the readout is on (V9).
                Group {
                    fieldList
                    LabeledContent("\(model.fields.count) of \(ReadoutDefaults.maxFields) fields") {
                        HStack(spacing: 8) {
                            addMenu
                            if !model.usesDefaults {
                                Button("Reset to Defaults") { model.resetToDefaults() }
                            }
                        }
                    }
                    Toggle(ReadoutSettingsCopy.compactToggle, isOn: Binding(get: { model.compact }, set: { model.setCompact($0) }))
                    Toggle(ReadoutSettingsCopy.colorToggle,
                           isOn: Binding(get: { model.colorByState }, set: { model.setColorByState($0) }))
                }
                .disabled(!model.optionsEnabled)
            }
        }
    }

    @ViewBuilder private var fieldList: some View {
        let fields = model.fields
        ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
            LabeledContent(model.title(of: field.metric)) {
                HStack(spacing: 8) {
                    Picker("Format", selection: Binding(get: { field.format }, set: { model.setFormat($0, at: index) })) {
                        ForEach(ReadoutPin.Format.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Format of \(model.title(of: field.metric))")
                    Button { model.move(at: index, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                        .accessibilityLabel("Move up")
                    Button { model.move(at: index, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index >= fields.count - 1)
                        .accessibilityLabel("Move down")
                    Button { model.remove(at: index) } label: { Image(systemName: "xmark") }
                        .disabled(fields.count <= 1)
                        .accessibilityLabel("Remove")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var addMenu: some View {
        Menu("Add Field") {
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
