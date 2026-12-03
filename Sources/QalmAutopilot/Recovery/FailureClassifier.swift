import Foundation
import QalmCore

/// The failure classes of PRD 6.3. Classify first, then act.
enum FailureClass: String, Sendable, Equatable, CaseIterable {
    /// HTTP 429/5xx, a timeout, an element not yet present: back off and retry the same call.
    case transient
    /// A stale node, nothing at the point, a selector that matched nothing: re-observe, then
    /// switch surface (a re-plan of the step on another surface).
    case groundingMiss
    /// The action ran but its post-condition is false: undo the step, retry once on another
    /// route, then re-plan.
    case wrongEffect
    /// A sign-in page, a permission dialog, a secure field: hand off, never retry.
    case environmentBlock
    /// Out of scope, a missing grant, a tainted argument: ask with the exact reason.
    case policyBlock
    /// A refusal, `max_tokens`, malformed input: fallback, one continue, then fail the step.
    case model
    /// The verifier could not confirm: re-observe and verify once more, then ask.
    case unverifiable
    /// The detectors of PRD 6.4 (not a 6.3 class, but recovered the same way: re-plan, then ask).
    case stall
    /// The actor asked for a new plan (`request_replan`).
    case actorRequest
}

/// What the re-planner is told about a failure (PRD 4.4 "Re-planning").
struct FailureRecord: Sendable, Equatable {
    var failureClass: FailureClass
    var step: Int
    var stepTitle: String
    var detail: String
    /// For a grounding miss: plan the step on another surface.
    var switchSurface = false

    var text: String {
        var s = "Step \(step) (\(stepTitle)) failed: \(failureClass.rawValue). \(detail)"
        if switchSurface { s += " Plan this step on a different surface (for example vision instead of ax, or a native tool)." }
        return s
    }

    var json: JSON {
        ["class": .string(failureClass.rawValue), "step": .int(Int64(step)), "title": .string(stepTitle),
         "detail": .string(detail), "switch_surface": .bool(switchSurface)]
    }
}

/// Code classification (PRD 6.3: code where it can be). Tool errors arrive as text, so the
/// signals are the messages the drivers and tools write.
enum FailureClassifier {
    /// Backoff before each retry of a transient failure (PRD 6.3: 0.5 s, 2 s, 6 s; 3 per call).
    static let backoff: [Duration] = [.milliseconds(500), .seconds(2), .seconds(6)]

    static func classify(toolError text: String) -> FailureClass? {
        let t = text.lowercased()
        if t.hasPrefix("refused:") || t.contains("outside the folders") || t.contains("not in the plan") { return .policyBlock }
        if ["not in the latest snapshot", "no pressable element", "no enabled menu item", "matched nothing",
            "no element", "no matching window", "the control changed"].contains(where: t.contains) { return .groundingMiss }
        if ["timed out", "timeout", "not responding", "temporarily unavailable", "try again later", "is busy",
            "not yet present", "not ready"].contains(where: t.contains) { return .transient }
        if ["sign in", "signin", "password", "captcha", "two-factor", "verification code", "permission dialog"].contains(where: t.contains) {
            return .environmentBlock
        }
        return nil
    }

    /// A model call that failed with an API error worth retrying (429 and 529 are retried by the
    /// client already; the engine adds 5xx and network drops).
    static func isTransient(_ error: ClaudeError) -> Bool {
        switch error {
        case .network: return true
        case .api(let status, let type, _):
            if let status, status == 429 || status >= 500 { return true }
            return type == "overloaded_error" || type == "rate_limit_error" || type == "api_error"
        case .missingKey, .unauthorized, .invalidResponse: return false
        }
    }

    /// Whether a transient tool failure may be retried without asking: reads and idempotent
    /// calls only. A checkable change might have landed; a non-idempotent one is never retried.
    static func mayRetry(_ tool: any AutopilotTool, effect: ToolEffect) -> Bool {
        effect == .read || tool.idempotency == .idempotent
    }
}
