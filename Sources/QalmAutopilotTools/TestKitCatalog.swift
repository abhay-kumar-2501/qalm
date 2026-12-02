import Foundation
import QalmCore

// The tier 1 catalogue built from caller-supplied services, for QalmAutopilotTestKit and
// qalm-eval only (PRD 10.1). It is SPI: the app never imports it (`@_spi(QalmTestKit)`), and the
// catalogue it returns is exactly `ToolCatalog.tools`, so the eval runs the real tools.

/// Everything the tools reach the system through, as public values.
@_spi(QalmTestKit) public struct AutopilotToolServices: Sendable {
    public var calendar: any CalendarStoring
    public var reminders: any RemindersStoring
    public var contacts: any ContactsLooking
    public var appleEvents: any AppleEventRunning
    public var workspace: any WorkspaceOpening
    public var processes: any ProcessRunning
    public var trash: any TrashService
    public var search: @Sendable (_ predicate: String, _ scopes: [URL], _ limit: Int) async -> [FileHit]
    public var frontmost: any FrontmostDocumentLocating
    public var verbs: any VerbRegistering & Sendable
    public var places: @Sendable () async -> [AutopilotPlace]
    public var savePlaces: @Sendable ([AutopilotPlace]) async -> Void
    public var showMailDrafts: Bool

    public init(calendar: any CalendarStoring, reminders: any RemindersStoring, contacts: any ContactsLooking,
                appleEvents: any AppleEventRunning, workspace: any WorkspaceOpening, processes: any ProcessRunning,
                trash: any TrashService,
                search: @escaping @Sendable (_ predicate: String, _ scopes: [URL], _ limit: Int) async -> [FileHit],
                frontmost: any FrontmostDocumentLocating, verbs: any VerbRegistering & Sendable,
                places: @escaping @Sendable () async -> [AutopilotPlace],
                savePlaces: @escaping @Sendable ([AutopilotPlace]) async -> Void, showMailDrafts: Bool = false) {
        self.calendar = calendar
        self.reminders = reminders
        self.contacts = contacts
        self.appleEvents = appleEvents
        self.workspace = workspace
        self.processes = processes
        self.trash = trash
        self.search = search
        self.frontmost = frontmost
        self.verbs = verbs
        self.places = places
        self.savePlaces = savePlaces
        self.showMailDrafts = showMailDrafts
    }

    var dependencies: ToolDependencies {
        let show = showMailDrafts
        return ToolDependencies(calendar: calendar, reminders: reminders, contacts: contacts, appleEvents: appleEvents,
                                workspace: workspace, processes: processes, trash: trash, search: search, frontmost: frontmost,
                                verbs: VerbBridge(verbs), places: PlacesAccess(all: places, save: savePlaces),
                                mailDrafts: MailDraftOptions(showDrafts: { show }))
    }
}

/// The production catalogue and post-condition evaluators over `AutopilotToolServices`.
@_spi(QalmTestKit) public enum AutopilotToolCatalog {
    public static func tools(_ services: AutopilotToolServices) -> [any AutopilotTool] {
        ToolCatalog.tools(services.dependencies)
    }

    public static func evaluators(_ services: AutopilotToolServices) -> [any PostconditionEvaluating] {
        ToolCatalog.evaluators(services.dependencies)
    }

    public static func trustedDirectory(_ services: AutopilotToolServices) -> any TrustedDirectory {
        ToolCatalog.trustedDirectory(services.dependencies)
    }
}
