import AppKit
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// Autopilot's face (spec 10A.2): the command bar row "Run with Autopilot", the plan card, the
/// task panel on ⌃⌥P, the confirmation, question and hand-over sheets, the Island posts and the
/// settings pane. It reaches the engine only through `context.autopilot`.
///
/// Idle cost: with no task there is no timer, no window and no observer other than one closure
/// subscription to the engine's snapshots. Nothing here posts input or takes focus: the panels
/// that appear by themselves are never made key.
@MainActor public final class AutopilotUIFeature: FeatureModule {
    public static let id: FeatureID = .autopilot
    public static let panelHotkey: HotkeyID = "autopilot.panel"
    public static let stopAllHotkey: HotkeyID = "autopilot.stopAll"

    private let context: AppContext
    private let logLocation: TaskLogLocation
    private var panels: AutopilotPanels?
    private var model: TaskPanelModel?
    private var surfaces: AutopilotSurfaces?
    private var observation: ObservationToken?
    private weak var observedControl: (any AutopilotControlling)?
    private var menuTargets: [AutopilotMenuAction] = []
    private var isRunning = false
    /// Seconds since the last key or mouse event, read when a notice is decided. The shell sets it
    /// (this target never touches input APIs); nil means unknown.
    public static var idleSeconds: () -> TimeInterval? = { nil }
    /// Tests inject a recorder; the real one posts through `UNUserNotificationCenter`.
    var notifier: any AutopilotNotifying = AutopilotSystemNotifier()
    /// Tests: no panel is built or shown.
    var headlessPanels = false
    private lazy var provider = AutopilotCommandProvider { [weak self] instruction, app in
        self?.run(instruction: instruction, targetApp: app)
    }

    public init(context: AppContext) {
        self.context = context
        self.logLocation = TaskLogLocation(baseDirectory: context.settingsDirectory)
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.panelHotkey, title: "Background tasks panel", feature: .autopilot,
                             defaultCombo: KeyCombo(keyCode: KeyCode.p, modifiers: [.control, .option])),
            handler: { [weak self] in self?.togglePanel() })
        // Ships unbound (4b binds it).
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.stopAllHotkey, title: "Stop all tasks", feature: .autopilot, defaultCombo: nil),
            handler: { [weak self] in self?.stopAll() })
    }

    // MARK: Lifecycle

    public func start() {
        isRunning = true
        attach()
    }

    public func stop() {
        isRunning = false
        observation?.cancel()
        observation = nil
        observedControl = nil
        surfaces?.clear()
        surfaces = nil
        panels?.closeAll()
        panels = nil
        model = nil
    }

    public var commandProviders: [any CommandProvider] { [provider] }

    public func makeSettingsView() -> AnyView? {
        let context = self.context
        let location = logLocation
        return AnyView(AutopilotSettingsView(
            model: AutopilotSettingsModel(settings: context.settings),
            requestContacts: { context.permissions.request(.contacts) },
            confirmLiftingDeny: { name in
                await context.confirm.confirm(ConfirmationRequest(
                    title: "Allow a background task to use \(name)?",
                    message: "\(name) is denied by default because it holds passwords, payments or system settings. Lifting this lets a background task act on it when a task needs it.",
                    confirmTitle: "Allow", style: .destructive))
            },
            chooseFolder: Self.chooseFolder,
            chooseApp: Self.chooseApp,
            revealLogs: {
                let folder = FileManager.default.fileExists(atPath: location.tasksDirectory.path) ? location.tasksDirectory : location.baseDirectory
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            },
            autopilot: context.autopilot))
    }

    public func menuItems() -> [NSMenuItem] {
        let open = AutopilotMenuAction { [weak self] in self?.showPanel() }
        let stop = AutopilotMenuAction { [weak self] in self?.stopAll() }
        menuTargets = [open, stop]
        let item = NSMenuItem(title: "Background Tasks", action: #selector(AutopilotMenuAction.run), keyEquivalent: "")
        item.target = open
        item.representedObject = open
        item.image = NSImage(systemSymbolName: "airplane", accessibilityDescription: nil)
        MenuShortcut.decorate(item, hotkey: Self.panelHotkey, registry: context.hotkeys)
        let stopItem = NSMenuItem(title: "Stop all tasks", action: #selector(AutopilotMenuAction.run), keyEquivalent: "")
        stopItem.target = stop
        stopItem.representedObject = stop
        // The menu is rebuilt each time it opens, so "Stop all tasks" shows only while one is active.
        return context.autopilot.tasks.contains { !$0.state.isFinished } ? [item, stopItem] : [item]
    }

    // MARK: Wiring to the engine

    /// Builds the model, panels and Island driver for the current `context.autopilot`, and again if
    /// the engine installed a different one since (it installs itself in its own `start()`).
    private func attach() {
        let control = context.autopilot
        if let observedControl, observedControl === control, model != nil { return }
        observation?.cancel()
        surfaces?.clear()
        let model = TaskPanelModel(control: control, location: logLocation)
        let panels = self.panels ?? AutopilotPanels()
        panels.headless = headlessPanels
        self.model = model
        self.panels = panels
        observedControl = control
        let settings = context.settings
        surfaces = AutopilotSurfaces(
            activities: context.activities,
            actions: AutopilotSurfaces.Actions(
                showPlanCard: { [weak panels, weak model] id in if let panels, let model { panels.showPlanCard(model: model, taskID: id) } },
                hidePlanCard: { [weak panels] in panels?.hidePlanCard() },
                showRequest: { [weak panels, weak model] id, requestID in
                    if let panels, let model { panels.showRequest(model: model, taskID: id, requestID: requestID) }
                },
                hideRequest: { [weak panels] in panels?.hideRequest() },
                approvePlan: { [weak model] id in model?.start(id) }),
            handlers: AutopilotIslandContent.Handlers(
                pauseOrResume: { [weak model] id in model?.togglePause(id) },
                stop: { [weak model] id in model?.stop(id) },
                answer: { [weak model] answer, id in model?.answer(answer, for: id) },
                approvePlan: { [weak model] id in model?.start(id) },
                undo: { [weak model] id in model?.undo(id) },
                open: { [weak self] id in self?.showPanel(selecting: id) },
                stopAll: { [weak self] in self?.stopAll() }, pauseAll: { [weak model] in model?.pauseAll() },
                resumeAll: { [weak model] in model?.resumeAll() }),
            skipPlanCard: { settings.get(.autopilotSkipPlanCard) },
            showDoneCard: { settings.get(AutopilotSettingKeys.showDoneCard) },
            taskPanelIsOpen: { [weak panels] in panels?.taskPanelIsVisible == true },
            appName: { AutopilotText.appName($0) },
            notifier: notifier, islandIsOn: { settings.get(.featureEnabled(.island)) }, idleSeconds: { Self.idleSeconds() })
        (notifier as? AutopilotSystemNotifier)?.onOpen = { [weak self] in self?.showPanel() }
        observation = control.observe { [weak self] tasks in self?.tasksChanged(tasks) }
        tasksChanged(control.tasks)
    }

    private func tasksChanged(_ tasks: [AutopilotTaskSnapshot]) {
        guard isRunning else { return }
        model?.apply(tasks)
        surfaces?.sync(tasks)
    }

    // MARK: Actions

    /// "Run with Autopilot" (and "Hand to Autopilot"): the first task shows what leaves the Mac,
    /// then the instruction is queued. The engine plans it; the plan card appears when it is ready.
    func run(instruction: String, targetApp: NSRunningApplication?) {
        guard isRunning else { return }
        attach()
        guard context.settings.get(AutopilotSettingKeys.firstRunAcknowledged) else {
            panels?.showFirstRun(onContinue: { [weak self] in
                self?.context.settings.set(AutopilotSettingKeys.firstRunAcknowledged, true)
                self?.run(instruction: instruction, targetApp: targetApp)
            }, onCancel: {})
            return
        }
        let id = context.autopilot.submit(instruction: instruction, originApp: Self.origin(of: targetApp))
        surfaces?.didSubmit(id)
        model?.select(id)
        tasksChanged(context.autopilot.tasks)
    }

    /// The app that was in front when the task was typed, for `frontmost_document`: the command
    /// bar's target app, else the frontmost app; never qalm itself.
    static func origin(of targetApp: NSRunningApplication?,
                       frontmost: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> AutopilotTaskOrigin? {
        guard let app = targetApp ?? frontmost,
              app.processIdentifier != NSRunningApplication.current.processIdentifier else { return nil }
        return AutopilotTaskOrigin(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    /// The menu item, the hotkey and the Island's Stop all: no model or panel needed.
    func stopAll() { context.autopilot.stopAll() }

    func togglePanel() {
        guard isRunning, let model = currentModel(), let panels else { return }
        surfaces?.panelOpened()
        panels.toggleTaskPanel(model: model, onExport: { [weak self] in self?.export($0) })
    }

    func showPanel(selecting id: TaskID? = nil) {
        guard isRunning, let model = currentModel(), let panels else { return }
        if let id { model.select(id) }
        surfaces?.panelOpened()
        panels.hidePlanCard()
        panels.hideRequest()
        panels.showTaskPanel(model: model, onExport: { [weak self] in self?.export($0) })
    }

    private func currentModel() -> TaskPanelModel? {
        attach()
        return model
    }

    // MARK: Export

    /// `⌘E`: the step log as Markdown, saved where the user chooses.
    private func export(_ id: TaskID) {
        guard let model else { return }
        Task { [weak self] in
            guard let text = await model.exportText(for: id) else { return }
            self?.save(export: text, id: id)
        }
    }

    private func save(export text: String, id: TaskID) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "autopilot-\(id.rawValue.prefix(8)).md"
        panel.canCreateDirectories = true
        let write: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
        if let window = panels?.taskPanel, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: write)
        } else {
            panel.begin(completionHandler: write)
        }
    }

    // MARK: Settings helpers

    private static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow"
        panel.message = "Choose a folder a background task may read and change."
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func chooseApp() -> (bundleID: String, name: String)? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        return (id, FileManager.default.displayName(atPath: url.path))
    }
}

@MainActor private final class AutopilotMenuAction: NSObject {
    private let body: @MainActor () -> Void
    init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    @objc func run() { body() }
}
