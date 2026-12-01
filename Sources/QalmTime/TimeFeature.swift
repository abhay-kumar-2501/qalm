import AppKit
import QalmCore
import SwiftUI

/// Timers, stopwatch, Pomodoro and My Schedule (spec sections 10.1 and 10.18).
///
/// All logic lives in pure types (`DurationParser`, `TimerBook`, `PomodoroState`,
/// `CalendarWindow`, `MeetingLinks`) and in `TimeController`; this class only wires them to the
/// `FeatureModule` lifecycle. Construction starts nothing.
@MainActor public final class TimeFeature: FeatureModule {
    public static let id: FeatureID = .time
    private let context: AppContext
    let controller: TimeController
    private lazy var provider = TimeCommandProvider(controller: controller)

    public convenience init(context: AppContext) {
        self.init(context: context, dependencies: .live())
    }

    init(context: AppContext, dependencies: TimeDependencies) {
        self.context = context
        self.controller = TimeController(context: context, dependencies: dependencies)
    }

    public func start() { controller.start() }
    public func stop() { controller.stop() }

    public var commandProviders: [any CommandProvider] { [provider] }

    public func makeSettingsView() -> AnyView? { nil }

    public func menuItems() -> [NSMenuItem] { [] }
}
