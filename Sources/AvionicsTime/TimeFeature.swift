import AppKit
import AvionicsCore
import SwiftUI

/// Timers, stopwatch, Pomodoro and My Schedule (spec sections 10.1 and 10.18).
///
/// Placeholder from the lead's foundation PR so the package builds and the shell can wire the
/// feature; owner B replaces the body. Keep the type name: the shell constructs it.
@MainActor public final class TimeFeature: FeatureModule {
    public static let id: FeatureID = .time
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
