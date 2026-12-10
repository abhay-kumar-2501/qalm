import AppKit
import QalmCore
import SwiftUI

/// Timers, stopwatch, Pomodoro and My Schedule (spec sections 10.1 and 10.18), plus the
/// Plan & time panel (design spec section 2).
///
/// All logic lives in pure types (`DurationParser`, `TimerBook`, `PomodoroState`,
/// `CalendarWindow`, `MeetingLinks`, `FocusLedger`) and in `TimeController`; this class only
/// wires them to the `FeatureModule` lifecycle. Construction starts nothing.
@MainActor public final class TimeFeature: FeatureModule {
    public static let id: FeatureID = .time
    /// Opens or closes Plan & time. No default binding (V2-SPEC 2.1 keeps thirteen defaults).
    static let panelHotkeyID: HotkeyID = "time.panel"

    private let context: AppContext
    let controller: TimeController
    /// Owns the panel; nothing exists until it is shown.
    let panel: TimePanelController
    private var menuTargets: [TimeMenuAction] = []
    private lazy var provider = TimeCommandProvider(controller: controller, openPanel: { [weak self] tab in
        self?.showPanel(tab: tab)
    })

    public convenience init(context: AppContext) {
        self.init(context: context, dependencies: .live())
    }

    init(context: AppContext, dependencies: TimeDependencies) {
        self.context = context
        self.controller = TimeController(context: context, dependencies: dependencies)
        self.panel = TimePanelController(context: context, controller: controller)
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.panelHotkeyID, title: "Plan & time", feature: .time, defaultCombo: nil),
            handler: { [weak self] in self?.togglePanel() })
    }

    public func start() {
        controller.start()
    }

    public func stop() {
        panel.tearDown()
        menuTargets = []
        controller.stop()
    }

    public var commandProviders: [any CommandProvider] { [provider] }

    public func makeSettingsView() -> AnyView? {
        AnyView(TimeSettingsView(settings: context.settings, permissions: context.permissions,
                                 sound: controller.deps.sound))
    }

    /// `time.calendarActivity`, the calendar switch (Settings > Time, or Events in the Island-only app),
    /// for a host that links it to the Island (`IslandFeature.follow(_:enabling:in:)`).
    public static var calendarActivityKey: SettingKey<Bool> { .timeCalendarActivity }

    /// Only the calendar switch (a `Section` for a grouped `Form`), for hosts that show no other Time settings.
    public static func calendarSettingsSection(context: AppContext) -> AnyView {
        AnyView(CalendarActivitySection(settings: context.settings, permissions: context.permissions))
    }

    /// "Plan & Time", then running timers, the stopwatch and the Pomodoro, one disabled line each.
    public func menuItems() -> [NSMenuItem] {
        let action = TimeMenuAction { [weak self] in self?.showPanel(tab: nil) }
        menuTargets = [action]
        let open = NSMenuItem(title: "Plan & Time", action: #selector(TimeMenuAction.run), keyEquivalent: "")
        open.target = action
        open.representedObject = action
        open.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        MenuShortcut.decorate(open, hotkey: Self.panelHotkeyID, registry: context.hotkeys)
        let lines = controller.menuLines().map { line in
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        }
        return [open] + lines
    }

    func togglePanel() { panel.toggle() }

    func showPanel(tab: TimePanelTab?) { panel.show(tab: tab) }
}

@MainActor final class TimeMenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}
