import AppKit
import AvionicsCore
import SwiftUI

/// Keep-awake, audio control, dimming and system commands (spec 0B branch 2).
///
/// Placeholder from the lead's foundation PR so the package builds and the shell can wire the
/// feature; owner E replaces the body. Keep the type name: the shell constructs it.
@MainActor public final class ControlFeature: FeatureModule {
    public static let id: FeatureID = .control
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
