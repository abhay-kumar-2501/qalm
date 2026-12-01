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

/// The readout controls: on/off, the ordered field list with formats, Compact and colour by state.
struct ReadoutSettingsSection: View {
    @State private var model: ReadoutSettingsModel
    @Environment(\.hudRendering) private var rendering

    init(context: AppContext) {
        _model = State(initialValue: ReadoutSettingsModel(context: context))
    }

    var body: some View {
        let a11y = rendering.accessibility
        VStack(alignment: .leading, spacing: 12) {
            Text(HUDFormat.label("Menu bar readout"))
                .font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .accessibilityAddTraits(.isHeader)

            Toggle("Show the readout in the menu bar", isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }))
                .toggleStyle(HUDToggleStyle())

            if model.sensorsOff {
                Text("Sensors are off. Turn them on in the Sensors pane to choose readout fields.")
                    .font(HUDFont.prose)
                    .foregroundStyle(HUDColor.secondaryText(a11y))
            } else {
                fieldList
                HStack(spacing: 8) {
                    addMenu
                    if !model.usesDefaults {
                        Button("Reset to defaults") { model.resetToDefaults() }
                            .buttonStyle(HUDButtonStyle(.secondary))
                    }
                    Spacer()
                    Text("\(model.fields.count) of \(ReadoutDefaults.maxFields)")
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.secondaryText(a11y))
                }
                Toggle("Compact (no space before the unit)", isOn: Binding(get: { model.compact }, set: { model.setCompact($0) }))
                    .toggleStyle(HUDToggleStyle())
                Toggle("Colour by state (amber and red at caution and warning)",
                       isOn: Binding(get: { model.colorByState }, set: { model.setColorByState($0) }))
                    .toggleStyle(HUDToggleStyle())
            }
        }
        .padding(HUDMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fieldList: some View {
        let a11y = rendering.accessibility
        let fields = model.fields
        return VStack(spacing: 4) {
            ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                HStack(spacing: 8) {
                    Text(model.title(of: field.metric))
                        .font(HUDFont.body)
                        .foregroundStyle(HUDColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Picker("Format", selection: Binding(get: { field.format }, set: { model.setFormat($0, at: index) })) {
                        ForEach(ReadoutPin.Format.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .accessibilityLabel("Format of \(model.title(of: field.metric))")
                    iconButton("chevron.up", label: "Move up", enabled: index > 0) { model.move(at: index, by: -1) }
                    iconButton("chevron.down", label: "Move down", enabled: index < fields.count - 1) { model.move(at: index, by: 1) }
                    iconButton("xmark", label: "Remove", enabled: fields.count > 1) { model.remove(at: index) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.divider(a11y), lineWidth: HUDMetrics.hairline))
            }
        }
        .animation(HUDMotion.resolved(.snap, for: a11y), value: fields)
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
        .menuStyle(.button)
        .fixedSize()
        .disabled(!model.canAdd || model.addable.isEmpty)
    }

    private func iconButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(HUDFont.micro)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? HUDColor.textPrimary : HUDColor.textTertiary)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}
