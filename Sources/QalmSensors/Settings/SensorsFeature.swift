import AppKit
import QalmCore
import SwiftUI

/// The sensors feature: its switch (`feature.sensors.enabled`) and Settings > Sensors pane.
/// The other public thing in this target.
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
