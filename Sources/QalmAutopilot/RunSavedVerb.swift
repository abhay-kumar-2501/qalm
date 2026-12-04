import Foundation
import QalmCore

/// `autopilot.runSaved` (10B.3, 3.7): "Run a saved Autopilot task". Registered by the engine's
/// feature while Autopilot is on; Automations call it.
///
/// - One parameter, `task` (text): the saved task, which is its instruction text.
/// - Effect `outward`: the caller (an Automation) needs the rule's trust confirmation.
/// - It only queues the task through `AutopilotControlling`. It never approves the plan: the
///   plan card still appears unless "Skip the plan card" applies, and every confirmation of 10A.5
///   still asks inside the run.
/// - Autopilot's own `verb_run` tool refuses `.autopilot` verbs, so a task cannot start a task.
enum RunSavedVerb {
    static let id = "autopilot.runSaved"
    static let parameter = "task"

    /// `autopilot` is read at run time (`context.autopilot`); nil means Autopilot is off.
    @MainActor static func make(autopilot: @escaping @MainActor @Sendable () -> (any AutopilotControlling)?) -> Verb {
        Verb(id: id, title: "Run background task", feature: .autopilot,
             parameters: [VerbParameter(name: parameter, title: "Task", kind: .text)],
             effect: .outward,
             describe: { params in
                 "Would ask a background task to: \(params[parameter]?.text ?? ""). A background task shows its plan first and asks before risky steps."
             },
             run: { params, _ in
                 guard let control = autopilot() else { return .failed("Background tasks are off") }
                 return run(params, autopilot: control)
             })
    }

    @MainActor static func run(_ params: [String: VerbValue], autopilot: any AutopilotControlling) -> VerbOutcome {
        let task = (params[parameter]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return .failed("the task is empty") }
        let id = autopilot.submit(instruction: task)
        if let snapshot = autopilot.tasks.first(where: { $0.id == id }), snapshot.state.isFinished {
            return .failed(snapshot.summary ?? "A background task could not start the task")
        }
        return .done("Background task queued; it shows its plan before it starts")
    }
}
