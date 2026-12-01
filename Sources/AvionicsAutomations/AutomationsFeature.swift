import AppKit
import AvionicsCore
import SwiftUI

/// Automations: rule engine, editor, templates, run log (spec 10B).
///
/// Placeholder from the lead's foundation PR so the package builds and the shell can wire the
/// feature; owner H replaces the body. Keep the type name: the shell constructs it.
@MainActor public final class AutomationsFeature: FeatureModule {
    public static let id: FeatureID = .automations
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
