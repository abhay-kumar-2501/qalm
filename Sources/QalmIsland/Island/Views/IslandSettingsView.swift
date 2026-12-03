import Observation
import QalmCore
import SwiftUI

/// Backs the Island part of Settings > Island & Menu Bar (spec 11.1). Reads and writes the
/// settings store and follows changes made elsewhere.
@MainActor @Observable final class IslandSettingsModel {
    private(set) var visible: Bool
    private(set) var display: IslandDisplayMode
    private(set) var expandOn: IslandExpandOn
    private(set) var rightGlyph: IslandIdleGlyph
    private(set) var pillWhenIdle: Bool
    private(set) var hideWhileSharing: Bool
    private(set) var quietInFocus: Bool
    private(set) var kinds: [ActivityKind: Bool] = [:]
    /// `system.focus` exists (open point 5); otherwise "Quiet in Focus" and the Focus switch are hidden.
    private(set) var focusAvailable: Bool

    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private var tokens: [ObservationToken] = []

    init(context: AppContext) {
        self.context = context
        let s = context.settings
        visible = s.get(.islandVisible)
        display = s.get(.islandDisplay)
        expandOn = s.get(.islandExpandOn)
        rightGlyph = s.get(.islandRightGlyph)
        pillWhenIdle = s.get(.islandPillWhenIdle)
        hideWhileSharing = s.get(.islandHideWhileSharing)
        quietInFocus = s.get(.islandQuietInFocus)
        focusAvailable = context.sensors.descriptor(IslandFocusSource.metric) != nil
        for kind in ActivityKind.allCases { kinds[kind] = s.get(.islandKindEnabled(kind)) }
        tokens = [
            s.observe(.islandVisible) { [weak self] in self?.visible = $0 },
            s.observe(.islandDisplay) { [weak self] in self?.display = $0 },
            s.observe(.islandExpandOn) { [weak self] in self?.expandOn = $0 },
            s.observe(.islandRightGlyph) { [weak self] in self?.rightGlyph = $0 },
            s.observe(.islandPillWhenIdle) { [weak self] in self?.pillWhenIdle = $0 },
            s.observe(.islandHideWhileSharing) { [weak self] in self?.hideWhileSharing = $0 },
            s.observe(.islandQuietInFocus) { [weak self] in self?.quietInFocus = $0 },
            context.sensors.observeCatalog { [weak self] in
                guard let self else { return }
                self.focusAvailable = self.context.sensors.descriptor(IslandFocusSource.metric) != nil
            },
        ]
        for kind in ActivityKind.allCases {
            tokens.append(s.observe(.islandKindEnabled(kind)) { [weak self] in self?.kinds[kind] = $0 })
        }
    }

    /// The readouts shown like the system's own: volume (and output, microphone) and brightness.
    static let readoutKinds: [ActivityKind] = [.audio, .brightness]

    var switchableKinds: [ActivityKind] { IslandKinds.switchable(focusAvailable: focusAvailable) }
    /// The other activity kinds, after the readouts.
    var activityKinds: [ActivityKind] { switchableKinds.filter { !Self.readoutKinds.contains($0) } }

    /// The metric pinned to the Island from the Telemetry inspector, if any.
    var pinnedMetric: MetricID? { rightGlyph.metric }

    func title(_ glyph: IslandIdleGlyph) -> String {
        glyph.title(metricTitle: glyph.metric.flatMap { context.sensors.descriptor($0)?.title })
    }

    func setVisible(_ on: Bool) { context.settings.set(.islandVisible, on) }
    func setDisplay(_ mode: IslandDisplayMode) { context.settings.set(.islandDisplay, mode) }
    func setExpandOn(_ mode: IslandExpandOn) { context.settings.set(.islandExpandOn, mode) }
    func unpinMetric() { context.settings.set(.islandRightGlyph, .none) }
    func setPillWhenIdle(_ on: Bool) { context.settings.set(.islandPillWhenIdle, on) }
    func setHideWhileSharing(_ on: Bool) { context.settings.set(.islandHideWhileSharing, on) }
    func setQuietInFocus(_ on: Bool) { context.settings.set(.islandQuietInFocus, on) }
    func isEnabled(_ kind: ActivityKind) -> Bool { kinds[kind] ?? true }
    func setEnabled(_ kind: ActivityKind, _ on: Bool) { context.settings.set(.islandKindEnabled(kind), on) }
}

/// Settings > Island & Menu Bar: native grouped form sections for the Island, then the menu bar
/// readout section.
struct IslandMenuBarSettingsView: View {
    let context: AppContext
    let readoutSection: AnyView
    @State private var model: IslandSettingsModel

    init(context: AppContext, readoutSection: AnyView) {
        self.context = context
        self.readoutSection = readoutSection
        _model = State(initialValue: IslandSettingsModel(context: context))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show the Island around the notch", isOn: binding(model.visible, model.setVisible))
                if model.visible {
                    Picker("Display", selection: binding(model.display, model.setDisplay)) {
                        ForEach(IslandDisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Open on", selection: binding(model.expandOn, model.setExpandOn)) {
                        ForEach(IslandExpandOn.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if let metric = model.pinnedMetric {
                        LabeledContent("Pinned metric") {
                            HStack {
                                Text(model.title(.metric(metric))).foregroundStyle(.secondary)
                                Button("Unpin") { model.unpinMetric() }
                            }
                        }
                    }
                }
            } header: {
                Text("Island")
            } footer: {
                Text("While nothing is happening the Island is exactly the notch. It never takes a click meant for the menu bar and never takes focus from your app.")
            }

            if model.visible {
                Section {
                    ForEach(IslandSettingsModel.readoutKinds, id: \.self, content: kindToggle)
                } header: {
                    Text("Readouts")
                } footer: {
                    Text("Shown next to the system's own readout. qalm never intercepts the brightness or volume keys and never changes either.")
                }

                Section("Activities") {
                    ForEach(model.activityKinds, id: \.self, content: kindToggle)
                }

                Section("Behavior") {
                    Toggle("Ask screen sharing to leave out the Island (some apps ignore this)",
                           isOn: binding(model.hideWhileSharing, model.setHideWhileSharing))
                    if model.focusAvailable {
                        Toggle("Quiet in Focus (no clipboard or snap activities)",
                               isOn: binding(model.quietInFocus, model.setQuietInFocus))
                    }
                    Toggle("Keep the pill on screen while idle on displays without a notch",
                           isOn: binding(model.pillWhenIdle, model.setPillWhenIdle))
                }
            }

            Section("Menu bar readout") {
                readoutSection
            }
        }
        .formStyle(.grouped)
        .hudEnvironment(context.hud)
    }

    private func kindToggle(_ kind: ActivityKind) -> some View {
        Toggle(IslandKinds.title(kind), isOn: Binding(get: { model.isEnabled(kind) }, set: { model.setEnabled(kind, $0) }))
    }

    private func binding<V>(_ value: V, _ set: @escaping (V) -> Void) -> Binding<V> {
        Binding(get: { value }, set: { set($0) })
    }
}
