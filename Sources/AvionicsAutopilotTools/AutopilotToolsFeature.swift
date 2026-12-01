import AppKit
import AvionicsCore
import SwiftUI

/// Autopilot tier 1 tools, handed to the engine through `context.autopilotTools` (spec 10A.3).
///
/// Placeholder from the lead's foundation PR so the package builds and the shell can wire the
/// feature; owner G replaces the body. Keep the type name: the shell constructs it.
@MainActor public final class AutopilotToolsFeature: FeatureModule {
    public static let id: FeatureID = .autopilot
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
