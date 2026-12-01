import AppKit
import CoreGraphics
import QalmCore
import SwiftUI

/// The Autopilot engine: loop, policy, audit, AX and capture drivers (spec 10A, branch 7.1).
///
/// `start()` installs the engine as `context.autopilot`; the UI target (G) and the
/// `autopilot.runSaved` verb reach it only through that protocol. With no task, nothing runs:
/// no timer, no observer, no connection. `stop()` interrupts every task and puts `NoAutopilot`
/// back.
@MainActor public final class AutopilotFeature: FeatureModule {
    public static let id: FeatureID = .autopilot
    private let context: AppContext
    private(set) var engine: AutopilotEngine?

    public init(context: AppContext) {
        self.context = context
    }

    public func start() {
        guard engine == nil else { return }
        let auditStore = AuditStore()
        let engine = AutopilotEngine(environment: AutopilotEnvironment(
            model: LiveAutopilotModel(client: AnthropicClient(secrets: context.secrets)),
            tools: context.autopilotTools,
            settings: context.settings,
            notices: context.notices,
            ax: LiveAXDriver(),
            capture: LiveWindowCapture(),
            screenRecordingGranted: { CGPreflightScreenCaptureAccess() },
            frontmostApp: { LiveFocus.frontmostBundleID() },
            reactivate: { LiveFocus.reactivate($0) },
            auditStore: auditStore,
            undoPerformer: FileUndoPerformer(other: EventKitUndoPerformer()),
            lifecycle: LiveLifecycle(),
            log: context.log))
        self.engine = engine
        context.autopilot = engine
        // A task that was running when qalm last quit or crashed is marked interrupted; nothing
        // resumes (10A.4 Lifecycle).
        Task.detached(priority: .utility) {
            let marked = auditStore.markUnfinishedAsInterrupted()
            if !marked.isEmpty { Log().info("Marked \(marked.count) unfinished task(s) interrupted", category: "autopilot") }
        }
    }

    public func stop() {
        engine?.interruptAll()
        engine = nil
        if context.autopilot is AutopilotEngine { context.autopilot = NoAutopilot() }
    }

    public var commandProviders: [any CommandProvider] { [] }
    public func makeSettingsView() -> AnyView? { nil }
    public func menuItems() -> [NSMenuItem] { [] }
}
