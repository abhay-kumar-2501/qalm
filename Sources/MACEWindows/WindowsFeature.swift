import AppKit
import MACECore
import SwiftUI

/// Placeholder for the Window manager feature. The feature owner replaces this file.
@MainActor public final class WindowsFeature: FeatureModule {
    public static let id: FeatureID = .windows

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
