import AppKit
import AvionicsCore
import SwiftUI

/// Text from screen, colour picker and snippets (spec sections 10.4, 10.5, 10.15).
///
/// Placeholder from the lead's foundation PR so the package builds and the shell can wire the
/// feature; owner D replaces the body. Keep the type name: the shell constructs it.
@MainActor public final class CaptureFeature: FeatureModule {
    public static let id: FeatureID = .capture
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
