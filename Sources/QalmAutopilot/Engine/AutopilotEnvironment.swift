import Foundation
import QalmCore

/// Pauses running tasks when the screen locks or the Mac sleeps (10A.4 Lifecycle). Installed only
/// while a task is active, so an idle Autopilot has no observer (10A.7 item 2).
@MainActor public protocol LifecycleObserving: AnyObject {
    func start(onSleepOrLock: @escaping @MainActor () -> Void)
    func stop()
}

/// Everything the engine touches outside itself, injectable for tests.
@MainActor public struct AutopilotEnvironment {
    public var model: any AutopilotModel
    public var tools: any AutopilotToolRegistering
    public var settings: any SettingsStoring
    public var notices: any NoticePresenting
    public var ax: any AXDriving
    public var capture: any WindowCapturing
    /// Screen Recording granted; tier 3 tools are offered only then (10A.7 item 12).
    public var screenRecordingGranted: @MainActor () -> Bool
    /// Bundle ID of the frontmost app.
    public var frontmostApp: @MainActor () -> String?
    /// Re-activates the user's app once if a target app activated itself (10A.3).
    public var reactivate: @MainActor (String) -> Void
    public var auditStore: AuditStore
    public var undoPerformer: any UndoPerforming
    public var resolveApp: @Sendable (String) -> String?
    public var appCategory: @Sendable (String) -> String?
    public var now: @Sendable () -> Date
    /// The engine's own waits (retry backoff, courtesy waits, rate limit windows), where nothing
    /// else happens meanwhile. With `now`, the clock every time-based decision reads.
    public var sleep: @Sendable (Duration) async throws -> Void
    /// A deadline raced against work in flight (the verifier's per-call timeout): returns after
    /// the duration. Separate from `sleep` so a test clock can skip waits at once yet fire a
    /// deadline only when its time has passed, never because a loaded machine ran a reply late.
    public var timer: @Sendable (Duration) async throws -> Void
    /// How long a tier 2 step waits while its app is frontmost before asking (10A.4: 60 s).
    public var courtesyTimeout: TimeInterval
    public var lifecycle: (any LifecycleObserving)?
    public var log: Log
    /// Per verifier call; a slower call is cancelled and counts as unverified (r3, fail closed).
    public var verifierTimeout: Duration
    /// The standing grants (PRD 8.2). In memory unless the feature passes the `grants.json` store.
    public var grants: GrantStore
    /// Finds the real Trash for an item; Undo exempts only that folder from the scope (L11).
    public var trashRoot: UndoJournal.TrashRootResolver
    public var governor: (any GovernorSensing)?

    public init(model: any AutopilotModel, tools: any AutopilotToolRegistering, settings: any SettingsStoring,
                notices: any NoticePresenting, ax: any AXDriving, capture: any WindowCapturing,
                screenRecordingGranted: @escaping @MainActor () -> Bool, frontmostApp: @escaping @MainActor () -> String?,
                reactivate: @escaping @MainActor (String) -> Void = { _ in }, auditStore: AuditStore,
                undoPerformer: any UndoPerforming = FileUndoPerformer(),
                resolveApp: @escaping @Sendable (String) -> String? = CallInspector.liveResolveApp,
                appCategory: @escaping @Sendable (String) -> String? = AppAccessPolicy.liveCategory,
                now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                timer: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                courtesyTimeout: TimeInterval = 60, lifecycle: (any LifecycleObserving)? = nil, log: Log = Log(),
                verifierTimeout: Duration = .seconds(30), grants: GrantStore? = nil,
                trashRoot: @escaping UndoJournal.TrashRootResolver = UndoJournal.liveTrashRoot,
                governor: (any GovernorSensing)? = nil) {
        self.trashRoot = trashRoot
        self.governor = governor
        self.grants = grants ?? GrantStore(now: now)
        self.model = model
        self.tools = tools
        self.settings = settings
        self.notices = notices
        self.ax = ax
        self.capture = capture
        self.screenRecordingGranted = screenRecordingGranted
        self.frontmostApp = frontmostApp
        self.reactivate = reactivate
        self.auditStore = auditStore
        self.undoPerformer = undoPerformer
        self.resolveApp = resolveApp
        self.appCategory = appCategory
        self.now = now
        self.sleep = sleep
        self.timer = timer
        self.courtesyTimeout = courtesyTimeout
        self.lifecycle = lifecycle
        self.log = log
        self.verifierTimeout = verifierTimeout
    }
}
