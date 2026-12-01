import AppKit
import AvionicsCore
import SwiftUI

/// The live sensor hub (spec 4.1). One of the two public things in this target.
///
/// Placeholder from the lead's foundation PR: an empty catalogue and no timers, so the shell can
/// install it today. Owner A replaces the body (scheduler, probes, history, quarantine) and may
/// change this initializer; keep the type name and its `SensorHubProviding` conformance.
@MainActor public final class LiveSensorHub: SensorHubProviding {
    /// The force stream, installed in `AppContext.force` together with the hub.
    public let force: any TrackpadForceProviding

    public init(power: any PowerStateProviding, settings: any SettingsStoring, log: Log) {
        self.force = NoTrackpadForce()
    }

    public var catalog: [MetricDescriptor] { [] }
    public func descriptor(_ id: MetricID) -> MetricDescriptor? { nil }
    public func latest(_ id: MetricID) -> MetricReading? { nil }
    public func history(_ id: MetricID) -> [MetricSample] { [] }
    public func subscribe(_ ids: Set<MetricID>, demand: SampleDemand,
                          _ onUpdate: @escaping @MainActor ([MetricReading]) -> Void) -> ObservationToken {
        ObservationToken {}
    }
    public func snapshot(_ categories: Set<MetricCategory>) async -> [MetricReading] { [] }
    public func observeCatalog(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
    public var load: SensorLoad { .idle }

    /// Stops every timer, listener and force subscription (Quit, or sensors switched off).
    public func shutDown() {}
}

/// The sensors feature: its switch (`feature.sensors.enabled`) and Settings > Sensors pane.
/// The other public thing in this target. Placeholder; owner A fills it in.
@MainActor public final class SensorsFeature: FeatureModule {
    public static let id: FeatureID = .sensors
    private let context: AppContext

    public init(context: AppContext) {
        self.context = context
    }

    public func start() {}
    public func stop() {}
    public var commandProviders: [any CommandProvider] { [] }
    public func makeSettingsView() -> AnyView? { nil }
    public func menuItems() -> [NSMenuItem] { [] }
}
