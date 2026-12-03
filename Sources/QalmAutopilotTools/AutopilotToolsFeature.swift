import AppKit
import QalmCore
import SwiftUI

/// What the tools reach the system through. `live(context:)` is the production set; tests
/// pass fakes.
struct ToolDependencies: Sendable {
    var calendar: any CalendarStoring
    var reminders: any RemindersStoring
    var contacts: any ContactsLooking
    var appleEvents: any AppleEventRunning
    var workspace: any WorkspaceOpening
    var processes: any ProcessRunning
    var trash: any TrashService
    var search: @Sendable (_ predicate: String, _ scopes: [URL], _ limit: Int) async -> [FileHit]
    var frontmost: any FrontmostDocumentLocating
    var verbs: VerbBridge
    var places: PlacesAccess
    var mailDrafts: MailDraftOptions

    @MainActor static func live(context: AppContext) -> ToolDependencies {
        let eventKit = EventKitStore()
        return ToolDependencies(
            calendar: eventKit, reminders: eventKit,
            contacts: SystemContacts(isEnabled: { await MainActor.run { context.settings.get(.autopilotContactsEnabled) } }),
            appleEvents: SystemAppleEventRunner(), workspace: SystemWorkspace(), processes: SystemProcessRunner(),
            trash: SystemTrash(),
            search: { predicate, scopes, limit in await runSearch(context, predicate, scopes, limit) },
            frontmost: AccessibilityDocumentLocator(), verbs: VerbBridge(context.verbs),
            places: PlacesAccess(
                all: { await MainActor.run { context.settings.get(.autopilotPlaces) } },
                save: { places in await MainActor.run { context.settings.set(.autopilotPlaces, places) } }),
            mailDrafts: MailDraftOptions(showDrafts: { MainActor.assumeIsolated { context.settings.get(.autopilotOpenMailDrafts) } }))
    }
}

@MainActor private func runSearch(_ context: AppContext, _ predicate: String, _ scopes: [URL], _ limit: Int) async -> [FileHit] {
    await context.fileSearch.search(predicate: predicate, scopes: scopes, limit: limit)
}

/// The tier 1 catalogue in the fixed order the engine sends it (10A.3).
enum ToolCatalog {
    static func tools(_ deps: ToolDependencies) -> [any AutopilotTool] {
        let files = FileServices(trash: deps.trash, processes: deps.processes, search: deps.search)
        var tools: [any AutopilotTool] = [
            CalendarFindTool(store: deps.calendar),
            CalendarCreateEventTool(store: deps.calendar),
            RemindersFindTool(store: deps.reminders),
            RemindersCreateListTool(store: deps.reminders),
            RemindersCreateTool(store: deps.reminders),
            FilesListTool(),
            FilesSearchTool(services: files),
            FilesStatTool(),
            FilesReadTextTool(),
            FilesMakeFolderTool(),
            FilesMoveTool(),
            FilesRenameTool(),
            FilesCopyTool(),
            FilesZipTool(services: files),
            FilesTrashTool(services: files),
            FilesWriteTextTool(),
            AppsOpenTool(workspace: deps.workspace),
            DocumentsOpenTool(workspace: deps.workspace),
            URLsOpenTool(workspace: deps.workspace),
            FinderSelectionTool(apps: deps.appleEvents),
            FrontmostDocumentTool(locator: deps.frontmost),
            MailFindTool(apps: deps.appleEvents),
            MailCreateDraftTool(apps: deps.appleEvents, options: deps.mailDrafts),
            MailCreateReplyDraftTool(apps: deps.appleEvents, options: deps.mailDrafts),
            MailReadThreadTool(apps: deps.appleEvents),
            MailSendTool(apps: deps.appleEvents),
            MessagesCreateDraftTool(workspace: deps.workspace),
            NotesCreateTool(apps: deps.appleEvents),
            SafariTabsTool(apps: deps.appleEvents),
            SafariTabTextTool(apps: deps.appleEvents),
        ]
        // Music and Spotify tools exist only when one of the two is installed (10A.3).
        if MusicPlayer.allCases.contains(where: { deps.workspace.isInstalled(bundleID: $0.bundleID) }) {
            tools.append(MusicPlayPlaylistTool(apps: deps.appleEvents, workspace: deps.workspace))
            tools.append(MusicPauseTool(apps: deps.appleEvents, workspace: deps.workspace))
        }
        tools += [
            VerbsListTool(bridge: deps.verbs),
            VerbRunTool(bridge: deps.verbs),
            ShortcutsRunTool(processes: deps.processes),
            ContactsFindTool(contacts: deps.contacts),
            PlacesResolveTool(places: deps.places),
            PlacesRememberTool(places: deps.places),
        ]
        return tools
    }
}

extension ToolCatalog {
    /// The post-condition evaluators for EventKit and Mail.
    /// The contacts as the engine's trusted store (PRD 8.5).
    static func trustedDirectory(_ deps: ToolDependencies) -> any TrustedDirectory { ContactsDirectory(contacts: deps.contacts) }

    static func evaluators(_ deps: ToolDependencies) -> [any PostconditionEvaluating] {
        [EventKitPostconditions(calendar: deps.calendar, reminders: deps.reminders),
         MailDraftPostconditions(apps: deps.appleEvents), MailSentPostconditions(apps: deps.appleEvents)]
    }
}

/// Autopilot tier 1 tools, handed to the engine through `context.autopilotTools` (spec 10A.3).
///
/// Nothing runs until a task calls a tool: `start()` registers the catalogue; there is no timer,
/// no observer and no network. The app a task was typed in front of arrives with each call
/// (`AutopilotToolCallContext.originApp`).
@MainActor public final class AutopilotToolsFeature: FeatureModule {
    public static let id: FeatureID = .autopilot
    private let context: AppContext
    private var registered: [String] = []
    private let makeDependencies: @MainActor (AppContext) -> ToolDependencies

    public init(context: AppContext) {
        self.context = context
        self.makeDependencies = { ToolDependencies.live(context: $0) }
    }

    init(context: AppContext, dependencies: @escaping @MainActor (AppContext) -> ToolDependencies) {
        self.context = context
        self.makeDependencies = dependencies
    }

    /// Names of the tools registered now, in order (for tests and Diagnostics).
    var registeredToolNames: [String] { registered }

    public func start() {
        stop()
        let deps = makeDependencies(context)
        for tool in ToolCatalog.tools(deps) {
            context.autopilotTools.register(tool)
            registered.append(tool.name)
        }
        // Post-condition kinds only this target can read (r3, PRD 6.1).
        for evaluator in ToolCatalog.evaluators(deps) { context.autopilotTools.registerEvaluator(evaluator) }
        context.autopilotTools.registerTrustedDirectory(ToolCatalog.trustedDirectory(deps))
    }

    public func stop() {
        for name in registered { context.autopilotTools.unregister(name: name) }
        registered = []
    }

    public var commandProviders: [any CommandProvider] { [] }
    public func makeSettingsView() -> AnyView? { nil }
    public func menuItems() -> [NSMenuItem] { [] }
}
