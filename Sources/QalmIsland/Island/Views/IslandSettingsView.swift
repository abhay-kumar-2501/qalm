import Observation
import QalmCore
import SwiftUI

/// Backs the Island part of Settings > Island & Menu Bar (spec 11.1). Reads and writes the
/// settings store and follows changes made elsewhere.
@MainActor @Observable final class IslandSettingsModel {
    private(set) var visible: Bool
    private(set) var display: IslandDisplayMode
    private(set) var expandOn: IslandExpandOn
    private(set) var leftGlyph: IslandIdleGlyph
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
        leftGlyph = s.get(.islandLeftGlyph)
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
            s.observe(.islandLeftGlyph) { [weak self] in self?.leftGlyph = $0 },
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

    var switchableKinds: [ActivityKind] { IslandKinds.switchable(focusAvailable: focusAvailable) }

    /// The built-in glyphs, plus the side's pinned metric while one is set (pinned from the
    /// Telemetry inspector), so the picker shows it and can switch away from it.
    func glyphOptions(_ current: IslandIdleGlyph) -> [IslandIdleGlyph] {
        IslandIdleGlyph.builtIn + (current.metric == nil ? [] : [current])
    }

    func title(_ glyph: IslandIdleGlyph) -> String {
        glyph.title(metricTitle: glyph.metric.flatMap { context.sensors.descriptor($0)?.title })
    }

    func setVisible(_ on: Bool) { context.settings.set(.islandVisible, on) }
    func setDisplay(_ mode: IslandDisplayMode) { context.settings.set(.islandDisplay, mode) }
    func setExpandOn(_ mode: IslandExpandOn) { context.settings.set(.islandExpandOn, mode) }
    func setLeftGlyph(_ glyph: IslandIdleGlyph) { context.settings.set(.islandLeftGlyph, glyph) }
    func setRightGlyph(_ glyph: IslandIdleGlyph) { context.settings.set(.islandRightGlyph, glyph) }
    func setPillWhenIdle(_ on: Bool) { context.settings.set(.islandPillWhenIdle, on) }
    func setHideWhileSharing(_ on: Bool) { context.settings.set(.islandHideWhileSharing, on) }
    func setQuietInFocus(_ on: Bool) { context.settings.set(.islandQuietInFocus, on) }
    func isEnabled(_ kind: ActivityKind) -> Bool { kinds[kind] ?? true }
    func setEnabled(_ kind: ActivityKind, _ on: Bool) { context.settings.set(.islandKindEnabled(kind), on) }
}

/// Settings > Island & Menu Bar, Island part, in the same style as the readout section: HUD
/// labels and toggles, standard pickers (5.8).
struct IslandSettingsSection: View {
    @State private var model: IslandSettingsModel
    @Environment(\.hudRendering) private var rendering

    init(context: AppContext) {
        _model = State(initialValue: IslandSettingsModel(context: context))
    }

    var body: some View {
        let a11y = rendering.accessibility
        VStack(alignment: .leading, spacing: 12) {
            heading("Island")
            Toggle("Show the Island around the notch", isOn: binding(model.visible, model.setVisible))
                .toggleStyle(HUDToggleStyle())
            if model.visible {
                picker("Display", selection: binding(model.display, model.setDisplay), IslandDisplayMode.allCases, \.title)
                picker("Open the tray on", selection: binding(model.expandOn, model.setExpandOn),
                       IslandExpandOn.allCases, \.title)
                picker("Left idle glyph", selection: binding(model.leftGlyph, model.setLeftGlyph),
                       model.glyphOptions(model.leftGlyph), model.title)
                picker("Right idle glyph", selection: binding(model.rightGlyph, model.setRightGlyph),
                       model.glyphOptions(model.rightGlyph), model.title)
                Toggle("Keep the pill on screen while idle (displays without a notch)",
                       isOn: binding(model.pillWhenIdle, model.setPillWhenIdle))
                    .toggleStyle(HUDToggleStyle())
                Toggle("Hide the Island while sharing the screen",
                       isOn: binding(model.hideWhileSharing, model.setHideWhileSharing))
                    .toggleStyle(HUDToggleStyle())
                if model.focusAvailable {
                    Toggle("Quiet in Focus (no clipboard or snap activities)",
                           isOn: binding(model.quietInFocus, model.setQuietInFocus))
                        .toggleStyle(HUDToggleStyle())
                }

                heading("Activities")
                ForEach(model.switchableKinds, id: \.self) { kind in
                    Toggle(IslandKinds.title(kind), isOn: Binding(get: { model.isEnabled(kind) },
                                                                  set: { model.setEnabled(kind, $0) }))
                        .toggleStyle(HUDToggleStyle())
                }
            }
            Text("The Island never takes a click meant for the menu bar and never takes focus from your app.")
                .font(HUDFont.prose)
                .foregroundStyle(HUDColor.secondaryText(a11y))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(HUDFormat.label(text))
            .font(HUDFont.label).tracking(HUDFont.labelTracking)
            .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            .accessibilityAddTraits(.isHeader)
    }

    private func picker<V: Hashable>(_ title: String, selection: Binding<V>, _ options: [V],
                                     _ name: KeyPath<V, String>) -> some View {
        picker(title, selection: selection, options) { $0[keyPath: name] }
    }

    private func picker<V: Hashable>(_ title: String, selection: Binding<V>, _ options: [V],
                                     _ name: @escaping (V) -> String) -> some View {
        Picker(title, selection: selection) {
            ForEach(options, id: \.self) { Text(name($0)).tag($0) }
        }
        .pickerStyle(.menu)
        .fixedSize()
    }

    private func binding<V>(_ value: V, _ set: @escaping (V) -> Void) -> Binding<V> {
        Binding(get: { value }, set: { set($0) })
    }
}

/// The whole "Island & Menu Bar" pane: the Island settings, then the readout section.
struct IslandMenuBarSettingsView: View {
    let context: AppContext
    let readoutSection: AnyView

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                IslandSettingsSection(context: context)
                Divider()
                readoutSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(HUDColor.accent)
        .hudEnvironment(context.hud)
    }
}

