import AppKit
import QalmCore
import SwiftUI

/// The sensors feature: its switch (`feature.sensors.enabled`) and Settings > Sensors pane.
/// The other public thing in this target.
///
/// The shell owns the hub's lifetime (it installs `LiveSensorHub` or `NoSensors` from the same
/// switch). The feature adds the pane and the one-time quarantine notice (spec 4.4).
@MainActor public final class SensorsFeature: FeatureModule {
    public static let id: FeatureID = .sensors
    private let context: AppContext
    private var catalogToken: ObservationToken?

    public init(context: AppContext) {
        self.context = context
    }

    public func start() {
        guard let hub = context.sensors as? LiveSensorHub else { return }
        showQuarantineNotice(hub)
        catalogToken = hub.observeCatalog { [weak self, weak hub] in
            guard let self, let hub else { return }
            self.showQuarantineNotice(hub)
        }
    }

    public func stop() {
        catalogToken?.cancel()
        catalogToken = nil
    }

    public var commandProviders: [any CommandProvider] { [] }

    public func makeSettingsView() -> AnyView? {
        let model = SensorsPaneModel(context: context)
        return AnyView(SensorsSettingsView(model: model))
    }

    public func menuItems() -> [NSMenuItem] { [] }

    /// One notice naming what the breaker switched off at launch (spec 4.4).
    private func showQuarantineNotice(_ hub: LiveSensorHub) {
        let probes = hub.consumeQuarantineNotice()
        guard !probes.isEmpty else { return }
        let titles = probes.map { id in hub.probeFactories.first { $0.id == id }.map { SensorsPaneModel.displayTitle(forProbe: id, fallback: $0.title) } ?? id }
        let navigator = context.navigator
        context.notices.show(Notice(
            id: "sensors.quarantine",
            title: "Some sensor readings were switched off",
            message: "qalm stopped during its last read of: \(titles.joined(separator: "; ")). "
                + "These readings stay off until macOS is updated or you try again in Settings > Sensors.",
            symbol: "sensor",
            actions: [Notice.Action(id: "open", title: "Open Settings", role: .primary) {
                navigator.openSettings(.sensors)
            }]))
    }
}
